R=/home/claude/vmroot; for m in proc sys dev; do mountpoint -q $R/$m || mount --bind /$m $R/$m; done
cp -r /home/claude/kit/payload/arch/intro/. $R/root/export/; chroot $R bash -c 'cd /root/export && bash install.sh' 2>&1 | grep -v 'missing firmware'| tail -${1:-12}
sh /home/claude/player/mkroot.sh
