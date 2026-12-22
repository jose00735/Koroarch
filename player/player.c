/* koroarch-player: shows one start-up intro, with sound, straight on the screen and the sound cards.
 *   koroarch-player play [dir]            plays the next intro (used by koroarch-intro.service)
 *   koroarch-player set-next NAME USB     remembers the next intro in the UEFI memory (USB is 0 or 1)
 *   koroarch-player get-next              prints it
 *   koroarch-player bench FILE            decodes a clip as fast as possible, without a screen
 * Everything is read into memory first, and /dev is held open, so the switch from the start-up files to
 * the real disk does not interrupt it. */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/fs.h>
#include <linux/input.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <sound/asound.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libswresample/swresample.h>
#include <tinyalsa/mixer.h>
#include <tinyalsa/pcm.h>

#define EFIVAR "/sys/firmware/efi/efivars/KoroarchIntro-6b0f3d52-6d0c-4c1e-9a55-1c8f0a5f7e21"
#define RATE 48000
#define QUEUE 10
#define BUFS 4

int koro_dev = -1; /* /dev, kept open for tinyalsa too */
static int run_dir = -1;
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static void nap(double s) { if (s > 0) { struct timespec t = {(time_t)s, (long)((s - (time_t)s) * 1e9)}; nanosleep(&t, NULL); } }
static void say(const char *f, ...) { va_list a; va_start(a, f); fprintf(stderr, "[%.3f] ", now()); vfprintf(stderr, f, a); fputc('\n', stderr); va_end(a); }

/* ---- the clip, in memory ---- */
struct mem { uint8_t *p; int64_t n, at; };
static int mem_read(void *o, uint8_t *b, int n) { struct mem *m = o; if (m->at >= m->n) return AVERROR_EOF; if (n > m->n - m->at) n = m->n - m->at; memcpy(b, m->p + m->at, n); m->at += n; return n; }
static int64_t mem_seek(void *o, int64_t p, int w) { struct mem *m = o; if (w == AVSEEK_SIZE) return m->n; if (w == SEEK_CUR) p += m->at; else if (w == SEEK_END) p += m->n; if (p < 0 || p > m->n) return -1; return m->at = p; }
static AVFormatContext *mem_open(const struct mem *src)
{
    struct mem *m = malloc(sizeof *m); *m = *src; m->at = 0;
    AVFormatContext *f = avformat_alloc_context();
    f->pb = avio_alloc_context(av_malloc(65536), 65536, 0, m, mem_read, NULL, mem_seek);
    if (avformat_open_input(&f, NULL, NULL, NULL) < 0 || avformat_find_stream_info(f, NULL) < 0) return NULL;
    return f;
}
static struct mem slurp(const char *path)
{
    struct mem m = {0}; struct stat s; int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0 || fstat(fd, &s)) return m;
    m.p = malloc(s.st_size + 1);
    while (m.n < s.st_size) { ssize_t r = read(fd, m.p + m.n, s.st_size - m.n); if (r <= 0) break; m.n += r; }
    close(fd); return m;
}
static AVCodecContext *codec(AVStream *st, int threads)
{
    const AVCodec *c = avcodec_find_decoder(st->codecpar->codec_id); if (!c) return NULL;
    AVCodecContext *x = avcodec_alloc_context3(c); avcodec_parameters_to_context(x, st->codecpar);
    x->pkt_timebase = st->time_base; x->thread_count = threads; x->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
    return avcodec_open2(x, c, NULL) < 0 ? NULL : x;
}

/* ---- sound: decoded completely before anything is shown ---- */
static int16_t *snd; static int64_t snd_n; /* stereo frames, 48 kHz; index 0 is time 0 of the clip */
static void load_sound(const struct mem *m, double volume)
{
    AVFormatContext *f = mem_open(m); if (!f) return;
    int s = av_find_best_stream(f, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0); if (s < 0) return;
    AVCodecContext *c = codec(f->streams[s], 1); if (!c) return;
    SwrContext *r = NULL; AVChannelLayout st = AV_CHANNEL_LAYOUT_STEREO; AVPacket *p = av_packet_alloc(); AVFrame *fr = av_frame_alloc();
    int64_t cap = 0; int first = 1, end = 0;
    while (!end) {
        int e = av_read_frame(f, p); if (e < 0) { end = 1; avcodec_send_packet(c, NULL); } else { if (p->stream_index == s) avcodec_send_packet(c, p); av_packet_unref(p); }
        while (avcodec_receive_frame(c, fr) >= 0) {
            if (!r) { swr_alloc_set_opts2(&r, &st, AV_SAMPLE_FMT_S16, RATE, &fr->ch_layout, fr->format, fr->sample_rate, 0, NULL); swr_init(r); }
            if (first) { first = 0; double t = fr->pts == AV_NOPTS_VALUE ? 0 : fr->pts * av_q2d(f->streams[s]->time_base); if (t > 0) snd_n = llrint(t * RATE); }
            int want = swr_get_out_samples(r, fr->nb_samples);
            if (snd_n + want > cap) { int64_t old = cap; cap = (snd_n + want) * 2 + RATE; snd = realloc(snd, cap * 4); memset(snd + old * 2, 0, (cap - old) * 4); }
            uint8_t *o = (uint8_t *)(snd + snd_n * 2); int got = swr_convert(r, &o, want, (const uint8_t **)fr->extended_data, fr->nb_samples);
            if (got > 0) snd_n += got;
        }
    }
    for (int64_t i = 0; i < snd_n * 2; i++) snd[i] = (int16_t)lrint(snd[i] * volume);
}

static _Atomic double t0;          /* when the clip started; 0 until then */
static atomic_int cards_ready, usb_ready, stop_all;
struct out { int card, dev, usb; };

static void loud(int card, int usb)
{   /* Sound cards start muted. The volume of the intro itself is applied to its samples. */
    struct mixer *m = mixer_open(card); if (!m) return;
    static const char *ok[] = {"Master", "Front", "Headphone", "Speaker", "PCM", "Line Out", "Line-Out", "Surround", "Center", "LFE", "Bass", NULL};
    for (unsigned i = 0; i < mixer_get_num_ctls(m); i++) {
        struct mixer_ctl *c = mixer_get_ctl(m, i); const char *n = mixer_ctl_get_name(c); int use = usb;
        for (int k = 0; ok[k]; k++) if (!strncmp(n, ok[k], strlen(ok[k]))) use = 1;
        if (!use || strstr(n, "Mic") || strstr(n, "Capture") || strstr(n, "IEC958") || strstr(n, "Line In")) continue;
        unsigned v = mixer_ctl_get_num_values(c);
        if (strstr(n, "Playback Switch") && mixer_ctl_get_type(c) == MIXER_CTL_TYPE_BOOL) for (unsigned k = 0; k < v; k++) mixer_ctl_set_value(c, k, 1);
        if (strstr(n, "Playback Volume") && mixer_ctl_get_type(c) == MIXER_CTL_TYPE_INT) for (unsigned k = 0; k < v; k++) mixer_ctl_set_percent(c, k, 100);
    }
    mixer_close(m);
}
static void *card_thread(void *arg)
{
    struct out o = *(struct out *)arg; free(arg);
    loud(o.card, o.usb);
    static const struct { int f, r; } tries[] = {{PCM_FORMAT_S16_LE, 48000}, {PCM_FORMAT_S32_LE, 48000}, {PCM_FORMAT_S24_3LE, 48000}, {PCM_FORMAT_S16_LE, 44100}, {PCM_FORMAT_S24_3LE, 44100}, {0, 0}};
    struct pcm *p = NULL; int k = 0;
    for (int again = 0; again < 20 && !atomic_load(&stop_all); again++) {
        for (k = 0; tries[k].r; k++) {
            struct pcm_config c = {.channels = 2, .rate = tries[k].r, .period_size = 512, .period_count = 4, .format = tries[k].f, .start_threshold = 512, .stop_threshold = 2048};
            p = pcm_open(o.card, o.dev, PCM_OUT, &c); if (p && pcm_is_ready(p)) goto open;
            if (p) pcm_close(p);
            p = NULL;
        }
        nap(0.1);
    }
    say("sound: card %d,%d could not be opened", o.card, o.dev); return NULL;
open:
    say("sound: card %d,%d ready (%s, %d Hz, format %d)", o.card, o.dev, o.usb ? "USB" : "built in", tries[k].r, tries[k].f);
    if (o.usb) atomic_store(&usb_ready, 1);
    atomic_fetch_add(&cards_ready, 1);
    while (atomic_load(&t0) == 0 && !atomic_load(&stop_all)) nap(0.002);
    double step = (double)RATE / tries[k].r, pos = (now() + 0.004 - atomic_load(&t0)) * RATE; int errs = 0;
    uint8_t buf[512 * 8]; int bytes = tries[k].f == PCM_FORMAT_S16_LE ? 2 : tries[k].f == PCM_FORMAT_S32_LE ? 4 : 3;
    while (pos < snd_n + 2048 && !atomic_load(&stop_all)) {
        uint8_t *b = buf;
        for (int i = 0; i < 512; i++, pos += step) {
            int64_t a = (int64_t)floor(pos); double q = pos - a;
            for (int ch = 0; ch < 2; ch++) {
                double v = a < 0 || a + 1 >= snd_n ? 0 : snd[a * 2 + ch] * (1 - q) + snd[a * 2 + 2 + ch] * q;
                if (bytes == 2) { int16_t x = (int16_t)lrint(v); memcpy(b, &x, 2); }
                else if (bytes == 4) { int32_t x = (int32_t)lrint(v * 65536); memcpy(b, &x, 4); }
                else { int32_t x = (int32_t)lrint(v * 256); memcpy(b, &x, 3); }
                b += bytes;
            }
        }
        if (pcm_writei(p, buf, 512) < 0) {
            if (++errs > 8) { say("sound: card %d,%d stopped: %s", o.card, o.dev, pcm_get_error(p)); break; }
            pcm_prepare(p); pos = (now() + 0.004 - atomic_load(&t0)) * RATE;
        }
    }
    pcm_close(p); return NULL;
}
/* Finds wired outputs, also ones that appear while the intro is playing. Bluetooth never shows up here. */
static void *find_cards(void *arg)
{
    (void)arg; static char used[32][16]; double began = now();
    while (!atomic_load(&stop_all)) {
        int real = 0, fresh = 0;
        for (int pass = 0; pass < 2; pass++) for (int c = 0; c < 32; c++) {
            char n[64]; snprintf(n, sizeof n, "snd/controlC%d", c);
            int fd = openat(koro_dev, n, O_RDWR | O_CLOEXEC | O_NONBLOCK); if (fd < 0) continue;
            struct snd_ctl_card_info ci = {0}; ioctl(fd, SNDRV_CTL_IOCTL_CARD_INFO, &ci); int usb = !strcmp((char *)ci.driver, "USB-Audio");
            for (int d = -1; !ioctl(fd, SNDRV_CTL_IOCTL_PCM_NEXT_DEVICE, &d) && d >= 0 && d < 16;) {
                struct snd_pcm_info pi = {.device = d, .stream = SNDRV_PCM_STREAM_PLAYBACK}; if (ioctl(fd, SNDRV_CTL_IOCTL_PCM_INFO, &pi)) continue;
                const char *id = (char *)pi.id; int hdmi = strcasestr(id, "HDMI") || strcasestr((char *)ci.name, "HDMI") || strcasestr(id, "DisplayPort");
                if (!usb && !hdmi && strcasestr(id, "Digital")) continue;
                if (!hdmi) real++;
                /* The monitor is used only when the PC has no other wired output at all. */
                if (used[c][d] || (hdmi && (real || pass == 0 || now() - began < 2.0))) continue;
                used[c][d] = 1; fresh++;
                struct out *o = malloc(sizeof *o); *o = (struct out){c, d, usb}; pthread_t t; pthread_create(&t, NULL, card_thread, o); pthread_detach(t);
            }
            close(fd);
        }
        nap(fresh ? 0.02 : 0.05);
    }
    return NULL;
}

/* ---- picture: decoding ---- */
static struct { AVFrame *f[QUEUE]; int r, n, end; pthread_mutex_t m; pthread_cond_t c; } q = {.m = PTHREAD_MUTEX_INITIALIZER, .c = PTHREAD_COND_INITIALIZER};
static AVRational vtb; static double fps = 60; static int cw, ch, full_range;
static struct mem clip;
static void put(AVFrame *f) { pthread_mutex_lock(&q.m); while (q.n == QUEUE) pthread_cond_wait(&q.c, &q.m); if (f) q.f[(q.r + q.n++) % QUEUE] = f; else q.end = 1; pthread_cond_broadcast(&q.c); pthread_mutex_unlock(&q.m); }
static AVFrame *take(void) { AVFrame *f = NULL; pthread_mutex_lock(&q.m); while (!q.n && !q.end) pthread_cond_wait(&q.c, &q.m); if (q.n) { f = q.f[q.r]; q.r = (q.r + 1) % QUEUE; q.n--; } pthread_cond_broadcast(&q.c); pthread_mutex_unlock(&q.m); return f; }
static AVFormatContext *vf; static AVCodecContext *vc; static int vs;
static int open_video(void)
{
    if (!(vf = mem_open(&clip)) || (vs = av_find_best_stream(vf, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0)) < 0) return -1;
    AVStream *s = vf->streams[vs]; int n = sysconf(_SC_NPROCESSORS_ONLN);
    if (!(vc = codec(s, n > 12 ? 12 : n))) return -1;
    vtb = s->time_base; if (s->avg_frame_rate.num) fps = av_q2d(s->avg_frame_rate); cw = s->codecpar->width; ch = s->codecpar->height; full_range = s->codecpar->color_range == AVCOL_RANGE_JPEG;
    return s->codecpar->format == AV_PIX_FMT_YUV420P || s->codecpar->format == AV_PIX_FMT_YUVJ420P ? 0 : -1;
}
static void *decode(void *arg)
{
    (void)arg; AVPacket *p = av_packet_alloc(); int end = 0;
    while (!end) {
        if (av_read_frame(vf, p) < 0) { end = 1; avcodec_send_packet(vc, NULL); }
        else { if (p->stream_index == vs) avcodec_send_packet(vc, p); av_packet_unref(p); }
        for (;;) { AVFrame *f = av_frame_alloc(); if (avcodec_receive_frame(vc, f) < 0) { av_frame_free(&f); break; } put(f); }
    }
    put(NULL); return NULL;
}

/* ---- picture: YUV to the screen's format, in parallel strips ---- */
static int mw, mh, ox, oy, dw, dh; /* screen, and where the clip goes */
static int *mapx;
__attribute__((target_clones("avx2", "default"), optimize("O3")))
static void line(const uint8_t *restrict y, const uint8_t *restrict u, const uint8_t *restrict v, uint32_t *restrict o, int w, int off, int gain, int rv, int gu, int gv, int bu)
{
    for (int i = 0; i < w; i++) {
        int c = (y[i] - off) * gain + 512, d = u[i] - 128, e = v[i] - 128;
        int r = (c + rv * e) >> 10, g = (c - gu * d - gv * e) >> 10, b = (c + bu * d) >> 10;
        r = r < 0 ? 0 : r > 255 ? 255 : r; g = g < 0 ? 0 : g > 255 ? 255 : g; b = b < 0 ? 0 : b > 255 ? 255 : b;
        o[i] = (uint32_t)r << 16 | (uint32_t)g << 8 | (uint32_t)b;
    }
}
__attribute__((target_clones("avx2", "default"), optimize("O3")))
static void twice(const uint8_t *restrict a, const uint8_t *restrict b, int wa, uint8_t *restrict o, int half)
{   /* chroma: blended between rows, then doubled sideways */
    uint8_t t[half + 1];
    for (int i = 0; i < half; i++) t[i] = (a[i] * wa + b[i] * (4 - wa) + 2) >> 2;
    t[half] = t[half - 1];
    for (int i = 0; i < half; i++) { o[2 * i] = t[i]; o[2 * i + 1] = (t[i] + t[i + 1] + 1) >> 1; }
}
static void strip(const AVFrame *f, uint8_t *dst, int pitch, int a, int b)
{
    uint8_t *yy = malloc(cw + 64), *uu = malloc(cw + 64), *vv = malloc(cw + 64), *y2 = malloc(dw + 64), *u2 = malloc(dw + 64), *v2 = malloc(dw + 64); uint32_t *o = malloc(mw * 4 + 64); memset(o, 0, mw * 4);
    int off = full_range ? 0 : 16, gain = full_range ? 1024 : 1192, rv = full_range ? 1613 : 1836, gu = full_range ? 192 : 218, gv = full_range ? 479 : 546, bu = full_range ? 1900 : 2163;
    for (int r = a; r < b; r++) {
        if (r < oy || r >= oy + dh) { memset(o + ox, 0, dw * 4); memcpy(dst + (size_t)r * pitch, o, mw * 4); continue; }
        double sy = dh == ch ? r - oy : (r - oy + 0.5) * ch / dh - 0.5; if (sy < 0) sy = 0; int y0 = (int)sy, y1 = y0 + 1 < ch ? y0 + 1 : y0, wy = dh == ch ? 0 : (int)((sy - y0) * 256);
        const uint8_t *Y = f->data[0] + (size_t)y0 * f->linesize[0];
        if (wy) { const uint8_t *Y1 = f->data[0] + (size_t)y1 * f->linesize[0]; for (int i = 0; i < cw; i++) yy[i] = (Y[i] * (256 - wy) + Y1[i] * wy) >> 8; Y = yy; }
        int c0 = y0 / 2, c1 = y0 & 1 ? c0 + 1 : c0 - 1; if (c1 < 0) c1 = 0; if (c1 >= ch / 2) c1 = ch / 2 - 1;
        twice(f->data[1] + (size_t)c0 * f->linesize[1], f->data[1] + (size_t)c1 * f->linesize[1], 3, uu, cw / 2);
        twice(f->data[2] + (size_t)c0 * f->linesize[2], f->data[2] + (size_t)c1 * f->linesize[2], 3, vv, cw / 2);
        const uint8_t *U = uu, *V = vv;
        if (dw != cw) {
            for (int i = 0; i < dw; i++) { int s = mapx[i] >> 8, w = mapx[i] & 255, s1 = s + 1 < cw ? s + 1 : s; y2[i] = (Y[s] * (256 - w) + Y[s1] * w) >> 8; u2[i] = U[s]; v2[i] = V[s]; }
            Y = y2; U = u2; V = v2;
        }
        line(Y, U, V, o + ox, dw, off, gain, rv, gu, gv, bu);
        memcpy(dst + (size_t)r * pitch, o, mw * 4);
    }
    free(yy); free(uu); free(vv); free(y2); free(u2); free(v2); free(o);
}
static struct { const AVFrame *f; uint8_t *d; int pitch, gen, left, n; pthread_mutex_t m; pthread_cond_t go, done; } job = {.m = PTHREAD_MUTEX_INITIALIZER, .go = PTHREAD_COND_INITIALIZER, .done = PTHREAD_COND_INITIALIZER};
static void *helper(void *a)
{
    int me = (int)(intptr_t)a, seen = 0;
    for (;;) {
        pthread_mutex_lock(&job.m); while (job.gen == seen) pthread_cond_wait(&job.go, &job.m); seen = job.gen; pthread_mutex_unlock(&job.m);
        strip(job.f, job.d, job.pitch, mh * me / job.n, mh * (me + 1) / job.n);
        pthread_mutex_lock(&job.m); if (!--job.left) pthread_cond_signal(&job.done); pthread_mutex_unlock(&job.m);
    }
    return NULL;
}
static void layout(void)
{
    double s = (double)mw / cw, t = (double)mh / ch; if (t < s) s = t;
    dw = (int)lrint(cw * s) & ~1; dh = (int)lrint(ch * s) & ~1; ox = (mw - dw) / 2; oy = (mh - dh) / 2;
    mapx = malloc(sizeof(int) * (dw + 1)); for (int i = 0; i < dw; i++) { double x = (i + 0.5) * cw / dw - 0.5; mapx[i] = x < 0 ? 0 : (int)(x * 256); }
    int n = sysconf(_SC_NPROCESSORS_ONLN); job.n = n > 8 ? 8 : n;
    for (int i = 0; i < job.n; i++) { pthread_t th; pthread_create(&th, NULL, helper, (void *)(intptr_t)i); }
}
static void paint(const AVFrame *f, uint8_t *d, int pitch)
{
    pthread_mutex_lock(&job.m); job.f = f; job.d = d; job.pitch = pitch; job.left = job.n; job.gen++; pthread_cond_broadcast(&job.go);
    while (job.left) pthread_cond_wait(&job.done, &job.m);
    pthread_mutex_unlock(&job.m);
}

/* ---- the screen ---- */
static int drm = -1; static uint32_t conn, crtc; static struct drm_mode_modeinfo mode;
static struct { uint8_t *p; uint32_t fb, pitch; double pts; } buf[BUFS];
static int dio(unsigned long r, void *a) { int e; do e = ioctl(drm, r, a); while (e < 0 && (errno == EINTR || errno == EAGAIN)); return e; }
static double hz(const struct drm_mode_modeinfo *m) { double v = m->clock * 1000.0 / (m->htotal * (double)m->vtotal); if (m->flags & DRM_MODE_FLAG_INTERLACE) v *= 2; return v; }
static int score(const struct drm_mode_modeinfo *m, const struct drm_mode_modeinfo *pref)
{
    if (m->hdisplay != pref->hdisplay || m->vdisplay != pref->vdisplay || (m->flags & DRM_MODE_FLAG_INTERLACE)) return -1;
    double k = hz(m) / fps, off = fabs(k - round(k)) / k; /* an exact multiple of the clip's rate is what looks smooth */
    int s = round(k) >= 1 && off < 0.004 ? 1000 : 0;
    if (s && round(k) == 1) s += 100;
    if (m->type & DRM_MODE_TYPE_PREFERRED) s += 50;
    return s + (int)(hz(m) / 10);
}
static int find_screen(void)
{
    struct drm_mode_card_res r = {0}; if (dio(DRM_IOCTL_MODE_GETRESOURCES, &r) || !r.count_connectors || !r.count_crtcs) return 0;
    uint32_t cs[64], cr[64], en[64], fb[64]; if (r.count_connectors > 64) r.count_connectors = 64;
    r.connector_id_ptr = (uintptr_t)cs; r.crtc_id_ptr = (uintptr_t)cr; r.encoder_id_ptr = (uintptr_t)en; r.fb_id_ptr = (uintptr_t)fb; r.count_fbs = 0;
    if (dio(DRM_IOCTL_MODE_GETRESOURCES, &r)) return 0;
    long best = 0;
    for (uint32_t i = 0; i < r.count_connectors; i++) {
        struct drm_mode_get_connector c = {.connector_id = cs[i]}; if (dio(DRM_IOCTL_MODE_GETCONNECTOR, &c) || c.connection != 1 || !c.count_modes) continue;
        struct drm_mode_modeinfo *ms = calloc(c.count_modes, sizeof *ms); uint32_t es[32]; if (c.count_encoders > 32) c.count_encoders = 32;
        c.modes_ptr = (uintptr_t)ms; c.encoders_ptr = (uintptr_t)es; c.count_props = 0; if (dio(DRM_IOCTL_MODE_GETCONNECTOR, &c)) { free(ms); continue; }
        struct drm_mode_modeinfo *pref = ms; for (uint32_t k = 0; k < c.count_modes; k++) if (ms[k].type & DRM_MODE_TYPE_PREFERRED) { pref = &ms[k]; break; }
        struct drm_mode_modeinfo *m = pref; for (uint32_t k = 0; k < c.count_modes; k++) if (score(&ms[k], pref) > score(m, pref)) m = &ms[k];
        uint32_t use = 0; struct drm_mode_get_encoder e = {.encoder_id = c.encoder_id}; if (c.encoder_id && !dio(DRM_IOCTL_MODE_GETENCODER, &e)) use = e.crtc_id;
        for (uint32_t k = 0; k < c.count_encoders && !use; k++) { e = (struct drm_mode_get_encoder){.encoder_id = es[k]}; if (!dio(DRM_IOCTL_MODE_GETENCODER, &e)) for (uint32_t z = 0; z < r.count_crtcs; z++) if (e.possible_crtcs >> z & 1) { use = cr[z]; break; } }
        long area = (long)m->hdisplay * m->vdisplay; if (use && area > best) { best = area; mode = *m; conn = cs[i]; crtc = use; }
        free(ms);
    }
    return best > 0;
}
static int open_screen(double limit)
{
    double began = now();
    while (now() - began < limit) {
        for (int i = 0; i < 8; i++) {
            char n[32]; snprintf(n, sizeof n, "dri/card%d", i); if ((drm = openat(koro_dev, n, O_RDWR | O_CLOEXEC)) < 0) continue;
            char name[32] = ""; struct drm_version v = {.name = name, .name_len = 31}; dio(DRM_IOCTL_VERSION, &v);
            int plain = !strncmp(name, "simple", 6) || !strncmp(name, "efidrm", 6) || !strncmp(name, "vesadrm", 7); /* the firmware's picture; the real driver follows */
            if (!(plain && now() - began < limit * 0.75) && find_screen()) { dio(DRM_IOCTL_SET_MASTER, NULL); say("screen: %s, %dx%d at %.2f Hz", name, mode.hdisplay, mode.vdisplay, hz(&mode)); return 0; }
            close(drm); drm = -1;
        }
        nap(0.03);
    }
    return -1;
}
static int make_buffers(void)
{
    mw = mode.hdisplay; mh = mode.vdisplay;
    for (int i = 0; i < BUFS; i++) {
        struct drm_mode_create_dumb c = {.width = mw, .height = mh, .bpp = 32}; if (dio(DRM_IOCTL_MODE_CREATE_DUMB, &c)) return -1;
        struct drm_mode_fb_cmd f = {.width = mw, .height = mh, .pitch = c.pitch, .bpp = 32, .depth = 24, .handle = c.handle}; if (dio(DRM_IOCTL_MODE_ADDFB, &f)) return -1;
        struct drm_mode_map_dumb m = {.handle = c.handle}; if (dio(DRM_IOCTL_MODE_MAP_DUMB, &m)) return -1;
        buf[i].p = mmap(NULL, c.size, PROT_READ | PROT_WRITE, MAP_SHARED, drm, m.offset); if (buf[i].p == MAP_FAILED) return -1;
        buf[i].fb = f.fb_id; buf[i].pitch = c.pitch;
    }
    return 0;
}
static double flip(uint32_t fb)
{   /* returns when the picture became visible, or 0 */
    struct drm_mode_crtc_page_flip f = {.crtc_id = crtc, .fb_id = fb, .flags = DRM_MODE_PAGE_FLIP_EVENT};
    for (int i = 0; dio(DRM_IOCTL_MODE_PAGE_FLIP, &f); i++) { if (errno != EBUSY || i > 40) return 0; nap(0.001); }
    struct pollfd p = {drm, POLLIN, 0}; if (poll(&p, 1, 300) <= 0) return now();
    char ev[256]; ssize_t n = read(drm, ev, sizeof ev); if (n < (ssize_t)sizeof(struct drm_event_vblank)) return now();
    struct drm_event_vblank *v = (void *)ev; double t = v->tv_sec + v->tv_usec / 1e6; return fabs(t - now()) < 0.2 ? t : now();
}
/* painted buffers wait here */
static struct { int free[BUFS], nf, ready[BUFS], nr, end; pthread_mutex_t m; pthread_cond_t c; } b = {.m = PTHREAD_MUTEX_INITIALIZER, .c = PTHREAD_COND_INITIALIZER};
static _Atomic double due; static atomic_int dropped;
static void *painter(void *arg)
{
    (void)arg; AVFrame *f;
    while ((f = take())) {
        double t = f->best_effort_timestamp * av_q2d(vtb);
        if (t + 0.5 / fps < atomic_load(&due) && q.n) { atomic_fetch_add(&dropped, 1); av_frame_free(&f); continue; }
        pthread_mutex_lock(&b.m); while (!b.nf) pthread_cond_wait(&b.c, &b.m); int i = b.free[--b.nf]; pthread_mutex_unlock(&b.m);
        paint(f, buf[i].p, buf[i].pitch); buf[i].pts = t; av_frame_free(&f);
        pthread_mutex_lock(&b.m); b.ready[b.nr++] = i; pthread_cond_broadcast(&b.c); pthread_mutex_unlock(&b.m);
    }
    pthread_mutex_lock(&b.m); b.end = 1; pthread_cond_broadcast(&b.c); pthread_mutex_unlock(&b.m); return NULL;
}
static int next_ready(void)
{
    int i = -1; pthread_mutex_lock(&b.m); while (!b.nr && !b.end) pthread_cond_wait(&b.c, &b.m);
    if (b.nr) { i = b.ready[0]; memmove(b.ready, b.ready + 1, --b.nr * sizeof(int)); } pthread_mutex_unlock(&b.m); return i;
}
static void give_back(int i) { pthread_mutex_lock(&b.m); b.free[b.nf++] = i; pthread_cond_broadcast(&b.c); pthread_mutex_unlock(&b.m); }

/* ---- which intro ---- */
static int read_next(char *name, size_t n, int *usb)
{
    char x[300]; int fd = open(EFIVAR, O_RDONLY | O_CLOEXEC); if (fd < 0) return -1;
    ssize_t r = read(fd, x, sizeof x - 1); close(fd); if (r <= 5) return -1;
    x[r] = 0; *usb = x[4] == '1'; snprintf(name, n, "%s", x + 5); return 0;
}
static int write_next(const char *name, int usb)
{
    char old[256] = "", x[300]; int ou = 0; if (!read_next(old, sizeof old, &ou) && !strcmp(old, name) && ou == usb) return 0; /* nothing to change, so nothing is written */
    int fd = open(EFIVAR, O_RDONLY | O_CLOEXEC); if (fd >= 0) { int fl; if (!ioctl(fd, FS_IOC_GETFLAGS, &fl)) { fl &= ~FS_IMMUTABLE_FL; ioctl(fd, FS_IOC_SETFLAGS, &fl); } close(fd); }
    uint32_t attr = 7; memcpy(x, &attr, 4); x[4] = usb ? '1' : '0'; int n = 5 + snprintf(x + 5, sizeof x - 5, "%s", name);
    fd = open(EFIVAR, O_WRONLY | O_CREAT | O_CLOEXEC, 0644); if (fd < 0) return -1;
    ssize_t w = write(fd, x, n); close(fd); return w == n ? 0 : -1;
}
static int choose(const char *dir, char *path, size_t n, int *usb)
{
    char want[256] = "", names[64][200]; int c = 0; struct dirent *e; DIR *d = opendir(dir); if (!d) return -1;
    while ((e = readdir(d)) && c < 64) { size_t l = strlen(e->d_name); if (l > 4 && l < 200 && !strcmp(e->d_name + l - 4, ".mp4")) strcpy(names[c++], e->d_name); }
    closedir(d); if (!c) return -1;
    unsigned k = 0; if (getrandom(&k, sizeof k, GRND_NONBLOCK) != sizeof k) k = (unsigned)time(NULL); k %= c;
    if (!read_next(want, sizeof want, usb)) for (int i = 0; i < c; i++) if (!strncmp(names[i], want, strlen(names[i]) - 4) && strlen(want) == strlen(names[i]) - 4) k = i;
    snprintf(path, n, "%s/%s", dir, names[k]); return 0;
}
static void state(const char *n, const char *text) { int fd = openat(run_dir, n, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644); if (fd >= 0) { if (write(fd, text, strlen(text)) < 0) {} close(fd); } }
static void ready(void)
{
    const char *s = getenv("NOTIFY_SOCKET"); if (!s) return;
    struct sockaddr_un a = {.sun_family = AF_UNIX}; snprintf(a.sun_path, sizeof a.sun_path, "%s", s); if (s[0] == '@') a.sun_path[0] = 0;
    int fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0); sendto(fd, "READY=1", 7, 0, (void *)&a, offsetof(struct sockaddr_un, sun_path) + strlen(s)); close(fd);
}
static double setting(const char *dir, const char *key, double def)
{
    char p[PATH_MAX], l[128]; snprintf(p, sizeof p, "%s/settings", dir); FILE *f = fopen(p, "r"); if (!f) return def;
    while (fgets(l, sizeof l, f)) if (!strncmp(l, key, strlen(key)) && l[strlen(key)] == '=') def = atof(l + strlen(key) + 1);
    fclose(f); return def;
}

static int play(const char *dir)
{
    char path[PATH_MAX]; int usb = 0; pthread_t t;
    mkdir("/run/koroarch-intro", 0755); run_dir = open("/run/koroarch-intro", O_DIRECTORY | O_CLOEXEC); koro_dev = open("/dev", O_DIRECTORY | O_CLOEXEC);
    if (choose(dir, path, sizeof path, &usb)) { say("no intros in %s", dir); return 1; }
    alarm(45); /* whatever happens, start-up goes on */
    clip = slurp(path); double vol = setting(dir, "volume", 60) / 100; vol = vol < 0 ? 0 : vol > 1 ? 1 : vol; int mute = setting(dir, "sound", 1) == 0;
    if (!clip.n || open_video()) { say("%s cannot be played", path); return 1; }
    say("intro: %s, %dx%d, %.2f pictures a second", path, cw, ch, fps);
    pthread_create(&t, NULL, decode, NULL);
    if (!mute) load_sound(&clip, vol * vol);
    double sound_from = now(); if (snd_n) pthread_create(&t, NULL, find_cards, NULL);
    if (open_screen(8)) { say("no screen"); return 1; }
    if (make_buffers()) { say("screen: no memory for pictures: %s", strerror(errno)); return 1; }
    layout(); for (int i = 0; i < BUFS; i++) b.free[b.nf++] = i;
    pthread_create(&t, NULL, painter, NULL);
    int cur = next_ready(); if (cur < 0) return 1;
    struct drm_mode_crtc sc = {.crtc_id = crtc, .fb_id = buf[cur].fb, .set_connectors_ptr = (uintptr_t)&conn, .count_connectors = 1, .mode = mode, .mode_valid = 1};
    if (dio(DRM_IOCTL_MODE_SETCRTC, &sc)) { say("screen refused the picture: %s", strerror(errno)); return 1; }
    char pid[32]; snprintf(pid, sizeof pid, "%d\n", getpid()); state("playing", pid); state("name", strrchr(path, '/') + 1); ready();
    if (snd_n) { /* the first picture stays until the sound card is awake, but never long */
        double lim = setting(dir, "wait", 3); while (now() - sound_from < lim && !(atomic_load(&cards_ready) && (!usb || atomic_load(&usb_ready)))) nap(0.004);
        say("sound: %d output(s) at the start", atomic_load(&cards_ready));
    }
    double length = vf->duration / (double)AV_TIME_BASE, refresh = 1 / hz(&mode), first = 0, last = 0, worst = 0; int shown = 1, late = 0, i;
    /* t0 is the moment the first picture is flipped again, so sound and picture share one clock */
    first = flip(buf[cur].fb); if (!first) first = now(); double base = buf[cur].pts; atomic_store(&t0, first - base);
    while ((i = next_ready()) >= 0) {
        double when = first - base + buf[i].pts; nap(when - refresh * 0.75 - now());
        double s = flip(buf[i].fb); if (!s) break;
        if (s > first + length + 0.5) { say("this PC is too slow for the clip; stopped at its normal length"); break; }
        give_back(cur); cur = i; shown++; last = s; double lag = s - when; if (lag > worst) worst = lag; if (lag > refresh * 1.5) late++;
        atomic_store(&due, lag > 1.0 / fps ? s + refresh - (first - base) : 0);
    }
    nap(first - base + buf[cur].pts + 1 / fps - now());
    double tail = first - base + (double)snd_n / RATE + 0.05 - now(); if (tail > 0 && tail < 2) nap(tail);
    atomic_store(&stop_all, 1);
    char sum[200]; snprintf(sum, sizeof sum, "shown=%d dropped=%d late=%d worst_ms=%.1f seconds=%.3f outputs=%d\n", shown, atomic_load(&dropped), late, worst * 1000, last - first + 1 / fps, atomic_load(&cards_ready));
    state("result", sum); say("done: %s", sum); return 0;
}
static int bench(const char *f)
{
    clip = slurp(f); if (!clip.n || open_video()) return 1; mw = cw; mh = ch; layout(); pthread_t t; double a = now(); pthread_create(&t, NULL, decode, NULL); AVFrame *x; int n = 0; uint8_t *d = malloc((size_t)mw * mh * 4);
    while ((x = take())) { paint(x, d, mw * 4); av_frame_free(&x); n++; }
    double e = now() - a; load_sound(&clip, 1); printf("%d pictures in %.2f s: %.0f a second (clip %.2f); sound %.3f s\n", n, e, n / e, fps, (double)snd_n / RATE);
    if (getenv("DUMP")) { FILE *o = fopen(getenv("DUMP"), "w"); fwrite(d, 4, (size_t)mw * mh, o); fclose(o); } return 0;
}
int main(int c, char **v)
{
    av_log_set_level(AV_LOG_ERROR); const char *a = c > 1 ? v[1] : "";
    if (!strcmp(a, "set-next") && c == 4) return write_next(v[2], atoi(v[3])) ? 1 : 0;
    if (!strcmp(a, "get-next")) { char n[256]; int u; if (read_next(n, sizeof n, &u)) return 1; printf("%s usb=%d\n", n, u); return 0; }
    if (!strcmp(a, "bench") && c == 3) return bench(v[2]);
    if (!strcmp(a, "play")) { int r = play(c > 2 ? v[2] : "/usr/share/koroarch/intros"); if (run_dir >= 0) unlinkat(run_dir, "playing", 0); _exit(r); }
    fprintf(stderr, "koroarch-player play [dir] | set-next NAME 0|1 | get-next | bench FILE\n"); return 2;
}
