#!/bin/bash

# Default destination alias
DEST_KEY="dta01"
VMS=()

usage() {
  echo "Usage:"
  echo "  $0 list                                      - list all VMs, their state, and disk paths"
  echo "  $0 [-d <dest>] <vm_1> [vm_2 ...]             - move disks for the specified VMs"
  echo ""
  echo "<dest> options for -d (default: dta01):"
  echo "  dta01        -> /mnt/dta01/libvirt/images"
  echo "  dta02        -> /mnt/dta02/libvirt/images"
  echo "  home         -> /var/lib/libvirt/images"
  echo "  /custom/path -> any arbitrary directory"
  echo ""
  echo "Examples:"
  echo "  $0 list"
  echo "  $0 Windows10                                 # moves to dta01"
  echo "  $0 -d dta02 Debian12-Template 1-Puppet-Server"
  echo "  $0 -d home zHomeDNS-clone                    # moves back to the system SSD"
}

# Print a table of all VMs and their disks
list_vms() {
  printf "%-42s %-12s %s\n" "VM NAME" "STATE" "DISK PATH"
  printf "%-42s %-12s %s\n" "------------------------------------------" "------------" "--------------------------------------------------"

  while IFS= read -r vm; do
    [ -z "$vm" ] && continue
    state=$(virsh domstate "$vm" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')

    # Get all file-backed disks for the VM
    mapfile -t disks < <(virsh domblklist "$vm" --details | awk '$1=="file" && $2=="disk" {for(i=4;i<=NF;i++) printf $i (i==NF?"\n":" ")}')

    if [ ${#disks[@]} -eq 0 ]; then
      printf "%-42s %-12s %s\n" "$vm" "$state" "(no file-backed disks)"
    else
      first=1
      for disk in "${disks[@]}"; do
        if [ $first -eq 1 ]; then
          printf "%-42s %-12s %s\n" "$vm" "$state" "$disk"
          first=0
        else
          printf "%-42s %-12s %s\n" "" "" "$disk"
        fi
      done
    fi
  done < <(virsh list --all --name)
}

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

# If the first argument is list, print the table and exit
if [ "$1" == "list" ]; then
  list_vms
  exit 0
fi

# Parse arguments (supports -d / --dest anywhere on the command line)
while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--dest)
      if [ -z "$2" ]; then
        echo "[ERROR] $1 requires a destination (dta01, dta02, home, or a path)."
        exit 1
      fi
      DEST_KEY="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "[ERROR] Unknown option: $1"
      usage
      exit 1
      ;;
    *)
      VMS+=("$1")
      shift
      ;;
  esac
done

if [ ${#VMS[@]} -eq 0 ]; then
  echo "[ERROR] No virtual machines specified."
  usage
  exit 1
fi

# Resolve destination alias to a directory path
case "$DEST_KEY" in
  dta01)
    DEST="/mnt/dta01/libvirt/images"
    ;;
  dta02)
    DEST="/mnt/dta02/libvirt/images"
    ;;
  home)
    DEST="/var/lib/libvirt/images"
    ;;
  *)
    # Custom path (strip trailing slash, if any)
    DEST="${DEST_KEY%/}"
    ;;
esac

echo "Target directory: $DEST"
mkdir -p "$DEST" || { echo "[ERROR] Failed to create directory $DEST"; exit 1; }

# Restore SELinux context on the target directory if SELinux is enabled (relevant on Fedora)
if command -v restorecon >/dev/null 2>&1 && selinuxenabled 2>/dev/null; then
  if command -v semanage >/dev/null 2>&1; then
    semanage fcontext -a -t virt_image_t "${DEST}(/.*)?" 2>/dev/null || true
  fi
  restorecon -R "$DEST" 2>/dev/null || true
fi

for vm in "${VMS[@]}"; do
  echo "=========================================="
  echo "Processing VM: $vm"

  state=$(virsh domstate "$vm" 2>/dev/null)
  if [ $? -ne 0 ]; then
    echo "[ERROR] Virtual machine '$vm' not found."
    continue
  fi

  if [ "$state" != "shut off" ]; then
    echo "[SKIP] VM '$vm' is currently '$state'. Shut it down first."
    continue
  fi

  mapfile -t disks < <(virsh domblklist "$vm" --details | awk '$1=="file" && $2=="disk" {for(i=4;i<=NF;i++) printf $i (i==NF?"\n":" ")}')

  if [ ${#disks[@]} -eq 0 ]; then
    echo "[INFO] No file-backed disks found for VM '$vm'."
    continue
  fi

  for disk in "${disks[@]}"; do
    filename=$(basename "$disk")
    target="$DEST/$filename"

    if [ "$disk" == "$target" ]; then
      echo "[SKIP] Disk is already at $target"
      continue
    fi

    if [ ! -f "$disk" ]; then
      echo "[ERROR] Disk file not found on disk: $disk"
      continue
    fi

    if [ -e "$target" ]; then
      echo "[ERROR] $target already exists in the target directory. Aborting move."
      continue
    fi

    echo "Moving: $disk -> $target"
    if mv -v "$disk" "$target"; then
      if virt-xml "$vm" --edit source.file="$disk" --disk source.file="$target"; then
        echo "[OK] Configuration for '$vm' updated."
      else
        echo "[ERROR] File moved, but updating XML via virt-xml failed."
      fi
    else
      echo "[ERROR] Failed to move $disk"
    fi
  done
done