#!/bin/bash
# vmrun.sh NAME SECONDS [extra kernel args]: boots the test system with a built-in sound card and a USB speaker
cd /home/claude/player/t; R=/home/claude/vmroot; n=$1; 
[ -f vars.fd ] || cp /usr/share/OVMF/OVMF_VARS_4M.fd vars.fd
timeout $2 qemu-system-x86_64 -machine q35 -m 2048 -cpu max -smp 2 -display none -device ${VGA:-VGA} -serial file:$n.log -monitor unix:$n.mon,server,nowait -net none \
 -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file=vars.fd -drive file=root.img,format=raw,if=virtio \
 -kernel $R/boot/vmlinuz-6.8.0-155-generic -initrd ${INITRD:-$R/boot/initramfs-linux.img} -append "root=LABEL=koroot rw quiet splash console=ttyS0 vt.global_cursor_default=0 $3" \
 -audiodev wav,id=a,path=$n-jack.wav -device intel-hda -device hda-output,audiodev=a -audiodev wav,id=u,path=$n-usb.wav -device qemu-xhci -device usb-audio,audiodev=u 2>$n.err
