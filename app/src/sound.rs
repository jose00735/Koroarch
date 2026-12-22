//! Records what this PC is playing (WASAPI loopback), and marks an instant on the screen, on the same clock.

#[cfg(windows)]
pub use win::{Card, Covers, Recorder, clock, window_covers_screen, flash, screen_size};

#[cfg(not(windows))]
pub struct Recorder;
#[cfg(not(windows))]
impl Recorder {
    pub fn start() -> Result<Self, String> {
        Err("Recording works on Windows only.".into())
    }
    pub fn stop(self) -> (Vec<f32>, u32, f64) {
        (Vec::new(), 48000, 0.0)
    }
}
#[cfg(not(windows))]
pub fn flash() -> Result<f64, String> {
    Err("Recording works on Windows only.".into())
}

#[cfg(not(windows))]
pub struct Card;
#[cfg(not(windows))]
impl Card {
    pub fn start(_rate: u32, _float: bool) -> Result<Self, String> {
        Err("Recording works on Windows only.".into())
    }
    pub fn path(&self) -> &str {
        ""
    }
    pub fn used(&self) -> bool {
        false
    }
    pub fn stop(self) -> (Vec<f32>, u32, f64) {
        (Vec::new(), 48000, 0.0)
    }
}
#[cfg(not(windows))]
pub fn clock() -> f64 {
    0.0
}
#[cfg(not(windows))]
pub fn window_covers_screen(_pid: u32) -> bool {
    false
}
#[cfg(not(windows))]
#[derive(Default)]
pub struct Covers;
#[cfg(not(windows))]
impl Covers {
    pub fn hide(&mut self, _emulator: u32) {}
}
#[cfg(not(windows))]
pub fn screen_size() -> (u32, u32) {
    (1920, 1080)
}

#[cfg(windows)]
mod win {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::mpsc::channel;
    use std::thread::JoinHandle;
    use std::time::Duration;

    use windows::Win32::Foundation::{CloseHandle, COLORREF, ERROR_PIPE_CONNECTED, GetLastError, HANDLE, HWND, LPARAM, LRESULT, RECT, WPARAM};
    use windows::Win32::Graphics::Dwm::DwmFlush;
    use windows::Win32::Graphics::Gdi::{CreateSolidBrush, UpdateWindow};
    use windows::Win32::Media::Audio::{
        AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK, IAudioCaptureClient, IAudioClient, IMMDeviceEnumerator, MMDeviceEnumerator, WAVEFORMATEX, WAVEFORMATEXTENSIBLE, eCapture, eConsole, eRender,
    };
    use windows::Win32::System::Com::{CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree};
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::Performance::{QueryPerformanceCounter, QueryPerformanceFrequency};
    use windows::Win32::Storage::FileSystem::{FILE_FLAGS_AND_ATTRIBUTES, PIPE_ACCESS_INBOUND, ReadFile};
    use windows::Win32::System::Pipes::{ConnectNamedPipe, CreateNamedPipeW, DisconnectNamedPipe, PIPE_NOWAIT, PIPE_READMODE_BYTE, PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE, PeekNamedPipe};
    use windows::Win32::UI::WindowsAndMessaging::{
        CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, EnumWindows, GWL_EXSTYLE, GetClassNameW, GetSystemMetrics, GetWindowLongW, GetWindowRect, GetWindowThreadProcessId, IsWindowVisible, MSG, PM_REMOVE, PeekMessageW, RegisterClassW, SM_CXSCREEN, SM_CYSCREEN, SW_HIDE, SW_SHOWNA, SW_SHOWNOACTIVATE, ShowWindow, ShowWindowAsync, WNDCLASSW, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
    };
    use windows::core::{BOOL, HSTRING, w};

    /// Seconds on the performance counter, the clock that WASAPI stamps its sound with.
    pub fn clock() -> f64 {
        let (mut c, mut f) = (0i64, 1i64);
        // SAFETY: both pointers are valid for the calls.
        unsafe {
            let _ = QueryPerformanceCounter(&raw mut c);
            let _ = QueryPerformanceFrequency(&raw mut f);
        }
        c as f64 / f as f64
    }

    /// Windows of other programs that sat on top of the emulator. They are hidden during the recording
    /// and shown again when this is dropped.
    #[derive(Default)]
    pub struct Covers(Vec<isize>);
    struct Search {
        emulator: u32,
        found: Vec<isize>,
    }
    impl Covers {
        pub fn hide(&mut self, emulator: u32) {
            let mut s = Search { emulator, found: Vec::new() };
            // SAFETY: the callback runs only during this call, while `s` is alive; stale handles only make the calls fail.
            unsafe {
                let _ = EnumWindows(Some(look), LPARAM(&raw mut s as isize));
                for h in s.found {
                    let _ = ShowWindowAsync(HWND(h as *mut _), SW_HIDE);
                    if !self.0.contains(&h) {
                        self.0.push(h);
                    }
                }
            }
        }
    }
    impl Drop for Covers {
        fn drop(&mut self) {
            for &h in &self.0 {
                // SAFETY: a handle that no longer exists only makes the call fail.
                let _ = unsafe { ShowWindowAsync(HWND(h as *mut _), SW_SHOWNA) };
            }
        }
    }
    /// Only always-on-top windows can cover a full-screen emulator. Parts of Windows itself (the taskbar, its menus) are left alone.
    unsafe extern "system" fn look(h: HWND, data: LPARAM) -> BOOL {
        // SAFETY: `data` is the `Search` of the running `hide` call; the other pointers are locals.
        unsafe {
            let s = &mut *(data.0 as *mut Search);
            let (mut pid, mut r, mut name) = (0u32, RECT::default(), [0u16; 64]);
            if !IsWindowVisible(h).as_bool() || GetWindowLongW(h, GWL_EXSTYLE) as u32 & WS_EX_TOPMOST.0 == 0 {
                return true.into();
            }
            GetWindowThreadProcessId(h, Some(&raw mut pid));
            let n = GetClassNameW(h, &mut name).max(0) as usize;
            let class = String::from_utf16_lossy(&name[..n]);
            let system = ["Shell_", "Windows.UI.", "Xaml", "TaskList", "TopLevelWindowForOverflow", "Progman", "WorkerW", "IME", "MSCTF"].iter().any(|p| class.starts_with(p));
            let sized = GetWindowRect(h, &raw mut r).is_ok() && r.right - r.left > 8 && r.bottom - r.top > 8;
            if sized && !system && pid != s.emulator && pid != std::process::id() {
                s.found.push(h.0 as isize);
            }
        }
        true.into()
    }

    pub fn screen_size() -> (u32, u32) {
        // SAFETY: reads two numbers.
        let (w, h) = unsafe { (GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)) };
        (u32::try_from(w).unwrap_or(1920).max(640) & !1, u32::try_from(h).unwrap_or(1080).max(480) & !1)
    }

    type Taken = (Vec<f32>, u32, f64);

    /// A sound card that exists only for the emulator. SDL, the sound library of all three emulators, can write to
    /// a file instead of a speaker. Here that file is a pipe, emptied exactly as fast as a real sound card would play.
    /// So it works with every speaker off, is not heard, and holds no other program's sound.
    pub struct Card {
        path: String,
        rate: u32,
        first: f64,
        stop: Arc<AtomicBool>,
        used: Arc<AtomicBool>,
        lines: Vec<JoinHandle<Vec<f32>>>,
    }
    struct Line(HANDLE);
    // SAFETY: a pipe handle may be used from any thread, and only one thread ever uses this one.
    unsafe impl Send for Line {}

    impl Card {
        pub fn start(rate: u32, float: bool) -> Result<Self, String> {
            let path = format!("\\\\.\\pipe\\koroarch-sound-{}", std::process::id());
            let (stop, used, first) = (Arc::new(AtomicBool::new(false)), Arc::new(AtomicBool::new(false)), clock());
            let mut card = Card { path: path.clone(), rate, first, stop: stop.clone(), used: used.clone(), lines: Vec::new() };
            // Several lines, because an emulator may open its sound again while it starts.
            for _ in 0..4 {
                // SAFETY: the name outlives the call; the handle is owned by the thread below.
                let h = unsafe { CreateNamedPipeW(&HSTRING::from(&path), FILE_FLAGS_AND_ATTRIBUTES(PIPE_ACCESS_INBOUND.0), PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_NOWAIT | PIPE_REJECT_REMOTE_CLIENTS, 4, 4096, 4096, 0, None) };
                if h.is_invalid() {
                    return Err("The sound line could not be opened.".into());
                }
                let (line, stop, used) = (Line(h), stop.clone(), used.clone());
                card.lines.push(std::thread::spawn(move || listen(&line, rate, float, first, &stop, &used)));
            }
            Ok(card)
        }
        pub fn path(&self) -> &str {
            &self.path
        }
        /// Whether the emulator really sent its sound here.
        pub fn used(&self) -> bool {
            self.used.load(Ordering::Relaxed)
        }
        pub fn stop(self) -> Taken {
            self.stop.store(true, Ordering::Relaxed);
            let mut all: Vec<f32> = Vec::new();
            for l in self.lines {
                let part = l.join().unwrap_or_default();
                if part.len() > all.len() {
                    all.resize(part.len(), 0.0);
                }
                for (a, p) in all.iter_mut().zip(&part) {
                    *a += p;
                }
            }
            (all, self.rate, self.first)
        }
    }

    fn listen(line: &Line, rate: u32, float: bool, first: f64, stop: &AtomicBool, used: &AtomicBool) -> Vec<f32> {
        let size = if float { 8 } else { 4 };
        let mut out: Vec<f32> = Vec::new();
        let (mut open, mut from, mut done) = (false, 0usize, 0usize);
        let mut buf = vec![0u8; 65536];
        let mut rest: Vec<u8> = Vec::new();
        while !stop.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(2));
            // SAFETY: the handle is valid until the end of this function, and every buffer outlives its call.
            unsafe {
                if !open {
                    // In this mode the call never waits: "already connected" is the good answer.
                    open = ConnectNamedPipe(line.0, None).is_err() && GetLastError() == ERROR_PIPE_CONNECTED;
                    if open {
                        from = ((clock() - first) * f64::from(rate)) as usize;
                        done = 0;
                        rest.clear();
                    }
                    continue;
                }
                let due = (((clock() - first) * f64::from(rate)) as usize).saturating_sub(from);
                while done < due {
                    let mut there = 0u32;
                    if PeekNamedPipe(line.0, None, 0, None, Some(&raw mut there), None).is_err() {
                        let _ = DisconnectNamedPipe(line.0);
                        open = false;
                        break;
                    }
                    if there == 0 {
                        // The emulator is late or paused. Time goes on, as with a real card.
                        if due - done > rate as usize / 10 {
                            done = due - rate as usize / 50;
                        }
                        break;
                    }
                    let want = ((due - done) * size - rest.len()).min(there as usize).min(buf.len());
                    let mut got = 0u32;
                    if ReadFile(line.0, Some(&mut buf[..want]), Some(&raw mut got), None).is_err() || got == 0 {
                        break;
                    }
                    used.store(true, Ordering::Relaxed);
                    rest.extend_from_slice(&buf[..got as usize]);
                    let whole = rest.len() / size;
                    let at = (from + done) * 2;
                    if out.len() < at + whole * 2 {
                        out.resize(at + whole * 2, 0.0);
                    }
                    for (i, f) in rest[..whole * size].chunks_exact(size / 2).enumerate() {
                        out[at + i] = if float { f32::from_le_bytes([f[0], f[1], f[2], f[3]]) } else { f32::from(i16::from_le_bytes([f[0], f[1]])) / 32768.0 };
                    }
                    rest.drain(..whole * size);
                    done += whole;
                }
            }
        }
        // SAFETY: this thread owns the handle and does not use it again.
        unsafe {
            let _ = CloseHandle(line.0);
        }
        out
    }

    /// Whether the program shows a window over the whole main screen.
    pub fn window_covers_screen(pid: u32) -> bool {
        struct Look(u32, bool);
        unsafe extern "system" fn each(h: HWND, data: LPARAM) -> BOOL {
            // SAFETY: `data` is the `Look` of the running call.
            unsafe {
                let s = &mut *(data.0 as *mut Look);
                let (mut pid, mut r) = (0u32, RECT::default());
                GetWindowThreadProcessId(h, Some(&raw mut pid));
                if pid == s.0 && IsWindowVisible(h).as_bool() && GetWindowRect(h, &raw mut r).is_ok() {
                    s.1 |= r.left <= 0 && r.top <= 0 && r.right >= GetSystemMetrics(SM_CXSCREEN) && r.bottom >= GetSystemMetrics(SM_CYSCREEN);
                }
            }
            true.into()
        }
        let mut s = Look(pid, false);
        // SAFETY: the callback runs only during this call.
        unsafe {
            let _ = EnumWindows(Some(each), LPARAM(&raw mut s as isize));
        }
        s.1
    }
    pub struct Recorder {
        stop: Arc<AtomicBool>,
        thread: JoinHandle<Result<Taken, String>>,
    }

    impl Recorder {
        pub fn start() -> Result<Self, String> {
            let stop = Arc::new(AtomicBool::new(false));
            let (tx, rx) = channel();
            let flag = stop.clone();
            let thread = std::thread::spawn(move || {
                let mut r = capture(&flag, || {
                    let _ = tx.send(());
                });
                // The output changed or went away in the middle: go on with the new one.
                while let Ok((had, rate, first)) = &mut r {
                    if flag.load(Ordering::Relaxed) {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(100));
                    if let Ok((more, r2, f2)) = capture(&flag, || {}) {
                        let at = ((f2 - *first) * f64::from(*rate)).max(0.0) as usize;
                        let n = (more.len() / 2) as u64 * u64::from(*rate) / u64::from(r2);
                        had.resize((at + n as usize).max(had.len() / 2) * 2, 0.0);
                        for i in 0..n as usize {
                            let k = (i as u64 * u64::from(r2) / u64::from(*rate)) as usize * 2;
                            had[(at + i) * 2] = more[k];
                            had[(at + i) * 2 + 1] = more[k + 1];
                        }
                    }
                }
                r.map_err(|e| format!("The sound could not be recorded: {} (code {:08X}). Check that Windows has a sound output.", e.message(), e.code().0))
            });
            if rx.recv_timeout(Duration::from_secs(5)).is_err() {
                stop.store(true, Ordering::Relaxed);
                return Err(thread.join().ok().and_then(Result::err).unwrap_or_else(|| "The sound recorder did not start.".into()));
            }
            Ok(Recorder { stop, thread })
        }
        /// Stereo samples, their rate, and the clock time of the first one.
        pub fn stop(self) -> Taken {
            self.stop.store(true, Ordering::Relaxed);
            self.thread.join().ok().and_then(Result::ok).unwrap_or((Vec::new(), 48000, clock()))
        }
    }

    fn capture(stop: &AtomicBool, ready: impl FnOnce()) -> windows::core::Result<Taken> {
        // SAFETY: plain COM use on one thread; every pointer comes from the interface that owns it and is used before release.
        unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            let all: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
            // Test setups without loopback support record a monitor input instead.
            let monitor = std::env::var_os("KOROARCH_TEST_MONITOR").is_some();
            let device = all.GetDefaultAudioEndpoint(if monitor { eCapture } else { eRender }, eConsole)?;
            let client: IAudioClient = device.Activate(CLSCTX_ALL, None)?;
            let format: *mut WAVEFORMATEX = client.GetMixFormat()?;
            let (channels, rate, bits, tag) = ((*format).nChannels as usize, (*format).nSamplesPerSec, (*format).wBitsPerSample, (*format).wFormatTag);
            let float = tag == 3 || (tag == 0xFFFE && { (*format.cast::<WAVEFORMATEXTENSIBLE>()).SubFormat }.data1 == 3);
            client.Initialize(AUDCLNT_SHAREMODE_SHARED, if monitor { 0 } else { AUDCLNT_STREAMFLAGS_LOOPBACK }, 10_000_000, 0, format, None)?;
            let source: IAudioCaptureClient = client.GetService()?;
            client.Start()?;
            let first = clock();
            ready();
            let mut out: Vec<f32> = Vec::with_capacity(rate as usize * 80);
            'all: while !stop.load(Ordering::Relaxed) {
                std::thread::sleep(Duration::from_millis(5));
                loop {
                    match source.GetNextPacketSize() {
                        Ok(0) => break,
                        Ok(_) => {}
                        Err(_) => break 'all, // the output is gone; what was heard so far stays
                    }
                    let (mut data, mut n, mut flags, mut at) = (std::ptr::null_mut::<u8>(), 0u32, 0u32, 0u64);
                    if source.GetBuffer(&raw mut data, &raw mut n, &raw mut flags, None, Some(&raw mut at)).is_err() {
                        break 'all;
                    }
                    // Nothing arrives while the PC is silent, so each packet is placed by its own time.
                    let t = if at > 0 { at as f64 / 1e7 } else { clock() - f64::from(n) / f64::from(rate) };
                    let want = ((t - first) * f64::from(rate)).round().max(0.0) as usize;
                    if want > out.len() / 2 + rate as usize / 100 {
                        out.resize(want * 2, 0.0);
                    }
                    for i in 0..n as usize {
                        for ch in 0..2 {
                            let k = i * channels + ch.min(channels - 1);
                            out.push(if flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0 {
                                0.0
                            } else if float {
                                data.cast::<f32>().add(k).read_unaligned()
                            } else if bits == 16 {
                                f32::from(data.cast::<i16>().add(k).read_unaligned()) / 32768.0
                            } else {
                                data.cast::<i32>().add(k).read_unaligned() as f32 / 2_147_483_648.0
                            });
                        }
                    }
                    let _ = source.ReleaseBuffer(n);
                }
            }
            let _ = client.Stop();
            CoTaskMemFree(Some(format.cast()));
            let end = ((clock() - first) * f64::from(rate)) as usize * 2;
            if out.len() < end {
                out.resize(end, 0.0);
            }
            Ok((out, rate, first))
        }
    }

    unsafe extern "system" fn proc(h: HWND, m: u32, w: WPARAM, l: LPARAM) -> LRESULT {
        // SAFETY: forwards exactly what Windows passed in.
        unsafe { DefWindowProcW(h, m, w, l) }
    }

    /// Fills the main screen with magenta for a moment. Returns the clock time at which it became visible.
    pub fn flash() -> Result<f64, String> {
        // SAFETY: a plain window created, shown and destroyed on this thread.
        unsafe {
            let module = GetModuleHandleW(None).map_err(|e| e.message())?;
            let class = WNDCLASSW { lpfnWndProc: Some(proc), hInstance: module.into(), lpszClassName: w!("KoroarchMark"), hbrBackground: CreateSolidBrush(COLORREF(0x00FF_00FF)), ..Default::default() };
            RegisterClassW(&raw const class);
            let h = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, w!("KoroarchMark"), w!(""), WS_POPUP, 0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN), None, None, Some(module.into()), None).map_err(|e| e.message())?;
            let _ = ShowWindow(h, SW_SHOWNOACTIVATE);
            let _ = UpdateWindow(h);
            let _ = DwmFlush();
            let shown = clock();
            let until = shown + 0.3;
            let mut m = MSG::default();
            while clock() < until {
                while PeekMessageW(&raw mut m, None, 0, 0, PM_REMOVE).as_bool() {
                    DispatchMessageW(&raw const m);
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            let _ = DestroyWindow(h);
            Ok(shown)
        }
    }
}
