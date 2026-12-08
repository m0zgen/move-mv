# move-vm.sh

A utility for listing KVM/libvirt virtual machine disk locations and safely moving them between storage paths with automatic XML configuration updates.

## Features

- **Summary list (`list`):** prints a table of all VMs with their current state and paths to all attached file-backed disks.
- **Flexible destination selection (`-d` / `--dest`):** supports short aliases (`dta01`, `dta02`, `home`) and arbitrary paths. Creates the target directory automatically if it does not exist.
- **Single and batch processing:** accepts one or more VM names per run.
- **SELinux support (Fedora/RHEL):** automatically applies the `virt_image_t` context to newly created directories to prevent `Permission denied` errors on VM startup.
- **Data safety:**
  - skips active VMs (`running`, `paused`);
  - ignores attached ISO images (`cdrom`);
  - aborts a move if a file with the same name already exists in the destination directory;
  - updates XML configuration via `virt-xml` only after `mv` succeeds.

## Requirements

- `libvirt-client` (`virsh`) and `virt-install` (`virt-xml`).
- `root` privileges (or `sudo`) to manage VMs and access image directories.

Install dependencies on Fedora/RHEL:
```bash
sudo dnf install -y libvirt-client virt-install