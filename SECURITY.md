# Security policy

nixlab runs VPNs, handles secrets and exposes services to your network, so security reports are welcome and taken seriously.

## Reporting a vulnerability

**Please don't open a public issue.** Report it privately through GitHub: [Report a vulnerability](https://github.com/thatbagu/nixlab/security/advisories/new). Only the maintainers can see the report.

Include what you can: the affected setting or component, the nixlab version, how to reproduce it, and what an attacker could do with it.

## What happens next

nixlab has one maintainer, so this is best effort:

- You'll get an acknowledgement, usually within a week.
- Once confirmed, the fix is developed privately and released as a patch release. The release notes describe it under **Security**, and a GitHub security advisory is published, crediting you unless you'd rather not be named.
- Please keep the issue private until the fix is released.

## Supported versions

nixlab is before 1.0. Security fixes come out as a patch release of the **[newest release](https://github.com/thatbagu/nixlab/releases/latest)'s minor version**. Older minor releases don't get fixes: upgrade to the latest one ([Upgrading](https://thatbagu.github.io/nixlab/updates.html#nixlabs-own-versions)).

## Scope

In scope: nixlab's own code and defaults, such as the NixOS modules, the Kubernetes platform and apps it configures, the `nixlab` tools, the template, and how they handle secrets, the VPN, the gateway and access between services.

A vulnerability in a project nixlab uses (NixOS, k3s, Traefik, Nextcloud, ...) belongs with that project. If nixlab's configuration makes it worse or exposes it, that part is in scope: tell us too.
