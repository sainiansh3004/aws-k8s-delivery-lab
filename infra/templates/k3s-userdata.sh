#!/bin/bash
# Rendered by Terraform templatefile(): only the k3s_version placeholder is substituted.
# Bootstraps a single-node k3s cluster on Amazon Linux 2023.
# Read the log after boot with `make shell`, then: sudo tail -n 100 /var/log/k3s-userdata.log
set -euxo pipefail
exec > >(tee -a /var/log/k3s-userdata.log) 2>&1

dnf -y install jq tar

# AL2023 has no k3s-selinux RPM, so skip it. AL2023 runs SELinux in permissive mode.
curl -sfL https://get.k3s.io | \
  INSTALL_K3S_VERSION="${k3s_version}" \
  INSTALL_K3S_SKIP_SELINUX_RPM=true \
  INSTALL_K3S_SELINUX_WARN=true \
  sh -s - server \
    --write-kubeconfig-mode 0600 \
    --node-name lab-node

# Wait until the node is Ready so the first deploy does not race the bootstrap.
for attempt in $(seq 1 60); do
  if /usr/local/bin/k3s kubectl get nodes 2>/dev/null | grep -q " Ready"; then
    echo "k3s node Ready after $attempt checks"
    break
  fi
  echo "waiting for k3s ($attempt/60)..."
  sleep 5
done

/usr/local/bin/k3s --version | head -n 1
/usr/local/bin/k3s kubectl get nodes -o wide
echo "k3s bootstrap finished"
