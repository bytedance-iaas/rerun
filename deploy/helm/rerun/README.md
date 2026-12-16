# rerun

## Features of ReRun

This template ships ReRun as an always-on cloud deployment that a team opens from a browser:

| feature | what it gives you |
|---|---|
| Web viewer | The ReRun viewer served over HTTPS behind a login, on a domain the gateway assigns. Nothing to install on the user's machine. |
| Catalog server | Register datasets once, then query them and stream them to training over gRPC. Clients read the files straight from TOS through presigned URLs, protected by signed tokens. |
| TOS direct read | Open a `tos://` dataset from the viewer. No AK/SK is baked in: each user is asked for their own when an operation first needs it, and bucket CORS is set up automatically. |
| One entry point | An APIG gateway puts the viewer and the catalog on a single domain. |

## Install

On the cluster where ReRun will be installed, open **配置管理 → 密钥** and create an **Opaque** Secret in the **same namespace as the release**:

| field | value |
|---|---|
| name | `rerun-secrets` |
| `server_token_secret` | 32 random bytes in base64, e.g. the output of `openssl rand -base64 32` |
| `web_htpasswd` | the login, as `<user>:<password hash>` — `openssl passwd -apr1` prints the hash |

Then set these under **参数配置**:

| value | set it to |
|---|---|
| **secrets.existingSecret** | `rerun-secrets` — required |
| **image.rerun** | the full image reference, tag included — required |
| **tos.region** | the region of your TOS buckets. Defaults to `cn-beijing`; both TOS endpoints are derived from it. |
| **catalog.storage** | the catalog's disk. Defaults to 100Gi of `ebs-essd`; it cannot be changed after the install. Confirm storage availability first. |

And choose the gateway the site is published on:

| gateway | set |
|---|---|
| Reuse an existing one (default) | Keep **apig.create** `false` and set **apig.existingId** to the instance id from the APIG console. It may stay empty when the cluster has exactly one gateway. Check that **apig.host** — an internal routing key, `<release>-web.apig.internal` by default — is not already used on that gateway. |
| Provision a new one | Set **apig.create** to `true` and list **apig.subnetIds**: subnets in this cluster's VPC, preferably two in different availability zones. Leave **apig.existingId** empty. It takes a few minutes, bills, and the gateway is deleted with the release unless **apig.retainOnDelete** is `true`. |

Name the release `rerun` and deploy.
The public address is the `*.volceapi.com` domain the gateway assigns, shown in the APIG console's service list.
