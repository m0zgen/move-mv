# move-vm.sh

A utility for listing KVM/libvirt virtual machine disk locations and safely moving them between storage paths with automatic XML configuration updates.

## Features

- **Summary list (`list`):** prints a table of all VMs with their current state and paths to all attached file-backed disks.
- **Flexible destination selection (`-d` / `--dest`):** supports short aliases (`dta01`, `dta02`, `home`) and arbitrary paths, resolved to an absolute path. Refuses `/` and creates missing directories automatically.
- **Dry run (`-n` / `--dry-run`):** checks directory permissions, cross-filesystem free space, existing files, and in-run filename collisions without modifying directories, files, SELinux labels, or VM XML.
- **Single and batch processing:** accepts one or more VM names per run, plus `--` to separate options from VM names.
- **SELinux support (Fedora/RHEL):** registers `virt_image_t` for the destination path (`semanage fcontext`) and runs `restorecon` on each moved disk.
- **Data safety:**
  - skips active VMs (`running`, `paused`);
  - ignores attached ISO images (`cdrom`);
  - aborts a move on destination or in-run filename collisions;
  - updates XML configuration via `virt-xml` only after `mv` succeeds, and rolls back `mv` if `virt-xml` fails.

## Requirements

- `libvirt-client` (`virsh`) and `virt-install` (`virt-xml`).
- Standard GNU coreutils (`realpath`, `stat`, `df`), plus `policycoreutils` / `policycoreutils-python-utils` on SELinux hosts.
- `root` privileges (or `sudo`) to manage VMs and access image directories.

Install dependencies on Fedora/RHEL:
```bash
sudo dnf install -y libvirt-client virt-install
```

## Installation

1. Save the script to `/usr/local/bin/move-vm.sh`.
2. Make it executable:
```bash
sudo chmod +x /usr/local/bin/move-vm.sh
```

## Usage

### Syntax

```bash
move-vm.sh list
move-vm.sh [-d <dest>] [-n|--dry-run] [--] <vm_name_1> [vm_name_2 ...]
```

### Options

| Option | Description |
| :--- | :--- |
| **`-d`, `--dest <dest>`** | Target alias or directory path (default: `dta01`) |
| **`-n`, `--dry-run`** | Validate permissions, free space, and name collisions without changing anything |
| **`-h`, `--help`** | Print usage help |
| **`--`** | End option parsing before VM names |

### Destination options (`-d` / `--dest`)

| Value | Target directory | Description |
| :--- | :--- | :--- |
| **`dta01`** *(default)* | `/mnt/dta01/libvirt/images` | Primary storage on `dta01` |
| **`dta02`** | `/mnt/dta02/libvirt/images` | Secondary storage on `dta02` |
| **`home`** | `/var/lib/libvirt/images` | Default `libvirt` directory (system SSD) |
| **`/custom/path`** | `/custom/path` | Any directory except `/` (relative paths resolve to absolute) |

### Examples

**1. List disk locations for all virtual machines:**
```bash
move-vm.sh list
```

**2. Preview a move before touching files:**
```bash
move-vm.sh -n -d dta02 Debian12-Template 1-Puppet-Server
```

**3. Move VMs to the default storage (`dta01`):**
```bash
move-vm.sh Debian12-Template Windows10
```

**4. Move a VM to the second drive (`dta02`):**
```bash
move-vm.sh -d dta02 test-blocky-installer
```

**5. Move a VM back to the system SSD (`home`):**
```bash
move-vm.sh -d home zHomeDNS-clone
```

**6. Move a VM to a custom directory:**
```bash
move-vm.sh -d /mnt/dta02/backup-vms RockyLinux-10
```

**7. Batch-move all shut-off VMs whose names contain `Puppet`:**
```bash
move-vm.sh $(virsh list --state-shutoff --name | grep Puppet)
```

## Important notes

- **Linked clones:** if you move a base template (for example, `Debian13-Template`) used as a `backing file` by linked clones, update each clone disk's backing file path afterward:
  ```bash
  qemu-img rebase -u -b /mnt/dta01/libvirt/images/Debian13-Template.qcow2 /path/to/clone_disk.qcow2
  ```
- **Dry-run limits:** space checks use apparent file size (`stat -Lc '%s'`), which overestimates sparse `qcow2` copies. ACLs, `immutable` flags, SELinux denials, and `virt-xml` errors can still fail during a real run.

## Notes / Caveats

> [!NOTE]
> Always ensure that the destination has enough free space and that you have the necessary permissions before moving VMs.

> [!TIP]
> Ensure that `virt-xml` is installed

> [!IMPORTANT]
> Tested on Fedora release 44 (Forty Four)

> [!WARNING]
> SELinux not tested completely; issues may arise if SELinux is enforcing.

> [!CAUTION]
> No Guarantees: This script has been tested on Fedora release 44 (Forty Four) and may not work as expected on other distributions or versions.