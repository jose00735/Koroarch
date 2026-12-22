cd /home/claude/player/t; export VGA=VGA,edid=on,xres=640,yres=480
( for i in $(seq 60); do sleep 0.7; echo "screendump /home/claude/player/t/s$i.ppm"; done | timeout 60 socat - UNIX-CONNECT:c1.mon,retry=20,interval=0.2 >/dev/null 2>&1 ) &
bash ../vmrun.sh c1 200; bash ../vmrun.sh c2 200; bash ../vmrun.sh c3 200
bash ../vmrun.sh c4 200 koroarch.intro=0
sh -c 'cd /tmp; rm -rf /tmp/bad; mkdir -p /tmp/bad/usr/share/koroarch/intros; cd /tmp/bad; for n in xbox ps1 ps2; do head -c 5000 /dev/urandom > usr/share/koroarch/intros/$n.mp4; done; find usr | bsdcpio -o -H newc --quiet > /tmp/bad.cpio'
cat /home/claude/vmroot/boot/initramfs-linux.img /tmp/bad.cpio > /tmp/bad.img; INITRD=/tmp/bad.img bash ../vmrun.sh c5 200
echo ALLDONE > batch.done
