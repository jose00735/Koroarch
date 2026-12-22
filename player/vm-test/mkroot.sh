R=/home/claude/vmroot; cd /home/claude/player/t
for m in dev sys proc; do mountpoint -q $R/$m && umount $R/$m; done
truncate -s 2G root.img; mkfs.ext4 -q -F -L koroot -d $R root.img
