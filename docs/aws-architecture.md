# Original cloud architecture and AWS adaptation

The 2024 exercise used DDNS, Certbot, Kubernetes Secrets and Nginx reverse proxy routing through an AWS load balancer to Plik, Wiki.js, OneTimeSecret and EJBCA. The reproducible local implementation restores those applications with their actual data dependencies.

For a real AWS deployment, the same service separation applies:

- Create an isolated cluster and private workloads on dedicated subnets; use AWS load-balancer integration for the public entry point and private DNS for internal services.
- Separate externally served Plik, Wiki.js and OneTimeSecret from the authenticated EJBCA admin endpoint. Use private connectivity for PKI administration and preserve client certificates with TLS passthrough or the vendor's supported client-certificate forwarding configuration.
- Replace temporary lab certificates with properly managed certificates; restrict security groups and use a DNS zone you control. Do not reuse the original DDNS records or checked-in certificates.
- Persistent workloads require a suitable EBS CSI StorageClass (or a deliberately designed managed database/storage alternative). Managed databases and secret stores are preferable in production. Review application versions, authentication, backup/restore and network isolation before opening access.
- Configure IAM, cluster access, monitoring, network policy enforcement and backups explicitly. The Kind lab's loopback guards are intentionally not an AWS provisioning script.

See the official [AWS Load Balancer Controller](https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/), [EBS CSI driver](https://docs.aws.amazon.com/eks/latest/userguide/ebs-csi.html), [EJBCA container documentation](https://docs.keyfactor.com/container/latest/ejbca/ejbca-container-set), and the [historical exercise](../legacy/README.md).

No AWS resources are provisioned by this repository's local workflow.
