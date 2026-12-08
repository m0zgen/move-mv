#!/bin/bash

DEST_KEY="dta01"
DRY_RUN=0
VMS=()

usage() {
  echo "Usage:"
  echo "  $0 list                                           - list all VMs, their state, and disk paths"
  echo "  $0 [-d <dest>] [-n|--dry-run] [--] <vm_1> [...]   - move disks for the specified VMs"
  echo ""
  echo "Options:"
  echo "  -d, --dest <dest>   target alias or path (default: dta01)"
  echo "  -n, --dry-run       check permissions, free space, and collisions without changing anything"
  echo "  -h, --help          show this help"
  echo ""
  echo "<dest> options for -d:"
  echo "  dta01        -> /mnt/dta01/libvirt/images"
  echo "  dta02        -> /mnt/dta02/libvirt/images"
  echo "  home         -> /var/lib/libvirt/images"
  echo "  /custom/path -> any directory (resolved to an absolute path)"
  echo ""
  echo "Examples:"
  echo "  $0 list"
  echo "  $0 -n -d dta02 Debian12-Template 1-Puppet-Server"
  echo "  $0 Windows10                                 # moves to dta01"
  echo "  $0 -d home zHomeDNS-clone                    # moves back to the system SSD"
}

get_vm_disks() {
  local vm="$1"
  while IFS= read -r target_dev; do
    [ -z "$target_dev" ] && continue
    virsh domblklist "$vm" --details | awk -v dev="$target_dev" '
      $1 == "file" && $2 == "disk" && $3 == dev {
        sub(/^[[:space:]]*file[[:space:]]+disk[[:space:]]+[^[:space:]]+[[:space:]]+/, "")
        print
      }
    '
  done < <(virsh domblklist "$vm" --details | awk '$1 == "file" && $2 == "disk" {print $3}')
}

nearest_existing_dir() {
  local p="$1"
  while [ ! -e "$p" ] && [ "$p" != "/" ]; do
    p=$(dirname -- "$p")
  done
  printf '%s\n' "$p"
}

fs_device() {
  df -Pk -- "$1" 2>/dev/null | awk 'NR == 2 {print $1}'
}

fs_avail_kb() {
  df -Pk -- "$1" 2>/dev/null | awk 'NR == 2 {print $4}'
}

file_size_kb() {
  local bytes
  bytes=$(stat -Lc '%s' -- "$1" 2>/dev/null) || return 1
  echo $(( (bytes + 1023) / 1024 ))
}

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

if [ "$1" == "list" ]; then
  printf "%-42s %-12s %s\n" "VM NAME" "STATE" "DISK PATH"
  printf "%-42s %-12s %s\n" "------------------------------------------" "------------" "--------------------------------------------------"
  while IFS= read -r vm; do
    [ -z "$vm" ] && continue
    state=$(virsh domstate "$vm" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')
    mapfile -t disks < <(get_vm_disks "$vm")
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
  exit 0
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--dest)
      if [ $# -lt 2 ] || [ -z "$2" ]; then
        echo "[ERROR] $1 requires a non-empty destination (dta01, dta02, home, or a path)."
        exit 1
      fi
      DEST_KEY="$2"
      shift 2
      ;;
    -n|--dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      VMS+=("$@")
      break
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

case "$DEST_KEY" in
  dta01) DEST="/mnt/dta01/libvirt/images" ;;
  dta02) DEST="/mnt/dta02/libvirt/images" ;;
  home)  DEST="/var/lib/libvirt/images" ;;
  /)
    echo "[ERROR] Refusing to use '/' as a VM image directory."
    exit 1
    ;;
  *)
    DEST=$(realpath -m -- "$DEST_KEY") || { echo "[ERROR] Invalid destination: $DEST_KEY"; exit 1; }
    if [ "$DEST" == "/" ]; then
      echo "[ERROR] Refusing to use '/' as a VM image directory."
      exit 1
    fi
    ;;
esac

echo "Target directory: $DEST"
if [ "$DRY_RUN" -eq 1 ]; then
  echo "[DRY-RUN] No directories, files, SELinux labels, or VM XML will be modified."
fi

if [ -e "$DEST" ] && [ ! -d "$DEST" ]; then
  echo "[ERROR] Destination exists and is not a directory: $DEST"
  exit 1
fi

dest_probe=$(nearest_existing_dir "$DEST")
if [ ! -d "$dest_probe" ] || [ ! -w "$dest_probe" ] || [ ! -x "$dest_probe" ]; then
  echo "[ERROR] No write/search permission on $dest_probe (for $DEST)."
  exit 1
fi

if [ "$DRY_RUN" -eq 0 ]; then
  mkdir -p -- "$DEST" || { echo "[ERROR] Failed to create directory $DEST"; exit 1; }
  dest_probe="$DEST"
elif [ ! -d "$DEST" ]; then
  echo "[DRY-RUN] Would create directory: $DEST (checked permissions on $dest_probe)"
fi

SELINUX_ACTIVE=0
if command -v restorecon >/dev/null 2>&1 && selinuxenabled 2>/dev/null; then
  SELINUX_ACTIVE=1
  fcontext_pattern="${DEST%/}(/.*)?"
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[DRY-RUN] Would ensure SELinux fcontext virt_image_t for $fcontext_pattern"
  else
    if command -v semanage >/dev/null 2>&1; then
      semanage fcontext -a -t virt_image_t "$fcontext_pattern" 2>/dev/null ||
        semanage fcontext -m -t virt_image_t "$fcontext_pattern" 2>/dev/null || true
    fi
    restorecon -- "$DEST" 2>/dev/null || true
  fi
fi

dest_dev=$(fs_device "$dest_probe")
dest_avail_kb=$(fs_avail_kb "$dest_probe")
planned_copy_kb=0
declare -A planned_targets=()
exit_code=0

for vm in "${VMS[@]}"; do
  echo "=========================================="
  echo "Processing VM: $vm"

  if ! state=$(virsh domstate -- "$vm" 2>/dev/null); then
    echo "[ERROR] Virtual machine '$vm' not found."
    exit_code=1
    continue
  fi

  if [ "$state" != "shut off" ]; then
    echo "[SKIP] VM '$vm' is currently '$state'. Shut it down first."
    continue
  fi

  mapfile -t disks < <(get_vm_disks "$vm")
  if [ ${#disks[@]} -eq 0 ]; then
    echo "[INFO] No file-backed disks found for VM '$vm'."
    continue
  fi

  for disk in "${disks[@]}"; do
    filename=$(basename -- "$disk")
    target="$DEST/$filename"

    disk_canon=$(realpath -m -- "$disk")
    target_canon=$(realpath -m -- "$target")

    if [ "$disk_canon" == "$target_canon" ]; then
      echo "[SKIP] Disk is already at $target"
      continue
    fi

    if [ ! -f "$disk" ]; then
      echo "[ERROR] Disk file not found on disk: $disk"
      exit_code=1
      continue
    fi

    src_dir=$(dirname -- "$disk")
    if [ ! -w "$src_dir" ] || [ ! -x "$src_dir" ]; then
      echo "[ERROR] No write/search permission on source directory: $src_dir"
      exit_code=1
      continue
    fi

    if [ -e "$target" ]; then
      echo "[ERROR] Name conflict: $target already exists."
      exit_code=1
      continue
    fi

    if [ -n "${planned_targets[$target_canon]+x}" ]; then
      echo "[ERROR] Name conflict within this run: $target already claimed by ${planned_targets[$target_canon]}."
      exit_code=1
      continue
    fi

    src_dev=$(fs_device "$src_dir")
    disk_kb=$(file_size_kb "$disk") || {
      echo "[ERROR] Could not read size of $disk"
      exit_code=1
      continue
    }

    if [ -n "$dest_dev" ] && [ "$src_dev" != "$dest_dev" ]; then
      projected_kb=$((planned_copy_kb + disk_kb))
      if [ -n "$dest_avail_kb" ] && [ "$projected_kb" -gt "$dest_avail_kb" ]; then
        echo "[ERROR] Insufficient space on $dest_probe: need ${projected_kb} KiB total, have ${dest_avail_kb} KiB."
        exit_code=1
        continue
      fi
      planned_copy_kb=$projected_kb
    fi

    planned_targets["$target_canon"]="$vm:$disk"

    if [ "$DRY_RUN" -eq 1 ]; then
      if [ -n "$dest_dev" ] && [ "$src_dev" == "$dest_dev" ]; then
        transfer_note="same filesystem rename"
      else
        transfer_note="cross-filesystem copy (~${disk_kb} KiB)"
      fi
      echo "[DRY-RUN] Move ($transfer_note): $disk -> $target"
      if [ "$SELINUX_ACTIVE" -eq 1 ]; then
        echo "[DRY-RUN] restorecon -- $target"
      fi
      echo "[DRY-RUN] virt-xml \"$vm\" --edit source.file=\"$disk\" --disk source.file=\"$target\""
      continue
    fi

    echo "Moving: $disk -> $target"
    if mv -v -- "$disk" "$target"; then
      if [ "$SELINUX_ACTIVE" -eq 1 ]; then
        restorecon -- "$target" 2>/dev/null || true
      fi

      if virt-xml "$vm" --edit source.file="$disk" --disk source.file="$target"; then
        echo "[OK] Configuration for '$vm' updated."
      else
        echo "[ERROR] Updating XML via virt-xml failed; rolling back file move."
        exit_code=1
        if mv -v -n -- "$target" "$disk"; then
          if [ "$SELINUX_ACTIVE" -eq 1 ]; then
            restorecon -- "$disk" 2>/dev/null || true
          fi
          echo "[OK] Rollback succeeded: $disk restored."
        else
          echo "[CRITICAL] Rollback failed. File remains at $target while XML points to $disk."
        fi
      fi
    else
      echo "[ERROR] Failed to move $disk"
      exit_code=1
    fi
  done
done

if [ "$DRY_RUN" -eq 1 ] && [ "$planned_copy_kb" -gt 0 ]; then
  echo "=========================================="
  echo "[DRY-RUN] Cross-filesystem space required: ${planned_copy_kb} KiB (available: ${dest_avail_kb:-unknown} KiB)"
fi

exit "$exit_code"