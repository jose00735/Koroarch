#!/usr/bin/env bash
# Started automatically by the Arch installation medium.
STAGE=/run/archiso/bootmnt
mkdir -p /root/archinst
cp -r "$STAGE"/archinst/. /root/archinst/
chmod 700 /root/archinst
cd /root/archinst || exit 1
clear
bash ./install.sh 2>&1 | tee /root/archinst/install.log
rc=${PIPESTATUS[0]}
mount -o remount,rw "$STAGE" 2>/dev/null
cp /root/archinst/install.log "$STAGE/archinst/install.log" 2>/dev/null
sync
if [ "$rc" -eq 75 ]; then
  echo
  echo " Stopped. Everything downloaded is saved on the Arch partition."
  echo " To go on, choose \"Continue installing Arch Linux\" in the start menu."
  echo " Restarting in 10 seconds..."
  sleep 10
  systemctl reboot
elif [ "$rc" -ne 0 ]; then
  echo
  echo "==================================================================="
  echo " The installation stopped (code $rc). Windows was not touched."
  echo " What was downloaded is kept."
  echo " - To continue:         bash /root/archinst/install.sh"
  echo " - To go to Windows:    reboot   (Windows is now the default)"
  echo " The log is saved on the ARCHSTAGE drive: archinst\\install.log"
  echo "==================================================================="
  exit "$rc"
fi
