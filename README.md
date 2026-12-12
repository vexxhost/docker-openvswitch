# `docker-openvswitch`

This repository contains a `Dockerfile` that builds the latest Open vSwitch
from source, with DPDK support enabled.  It focuses on a few specific things:

- Isolated build stages that minimize final image size
- Isolated network access during build stages to improve reproducibility
  and security
- Downstream patches to improve performance and stability

This image is primarily built to be consumed by [Atmosphere](https://github.com/vexxhost/atmosphere),
however it may be useful for other projects as well.

## Building Python wheels

`ghcr.io/vexxhost/openvswitch-dev` is a build input, not a runtime image.
It contains the public headers and a position-independent `libopenvswitch.a`
from the same patched source as the switch. It targets Ubuntu 22.04 and
newer and omits DPDK and OpenSSL. CI builds both images for amd64 and arm64
with matching tags.

For example, in a Python builder with a compiler and Python headers, mount
the development image and build the constrained `ovs` package from source:

```dockerfile
RUN --mount=type=bind,from=ghcr.io/vexxhost/openvswitch-dev:branch-3.3,target=/ovs-dev \
    CPPFLAGS=-I/ovs-dev/usr/include LDFLAGS=-L/ovs-dev/usr/lib \
    uv pip install --no-cache --no-binary ovs -c /upper-constraints.txt ovs
RUN python -c 'import ovs.json; assert ovs.json.PARSER == ovs.json.PARSER_C'
```

Pin the image by digest in production. Keep the parser check because the
Python package can silently fall back to a pure-Python build.

## Release helper

The release workflow creates or refreshes a GitHub draft release from the pinned
Open vSwitch commit and the local quilt patch stack whenever changes merge to
`main`. The draft can then be promoted in GitHub once reviewed.

The helper describes `OVS_COMMIT` against the upstream Open vSwitch tags and
adds the number of patches listed in `patches/series`. For example, an
`OVS_COMMIT` described as `v3.3.9-4-g...` with two local patches becomes
`v3.3.9-6`.

Run the built-in tests with:

```shell
uv run hack/release.py --self-test
```

To create or refresh the GitHub draft release locally:

```shell
GITHUB_REPOSITORY=vexxhost/docker-openvswitch uv run hack/release.py
```

The release path uses `GITHUB_TOKEN` or `GH_TOKEN` for authentication. The Open
vSwitch source must be checked out at `./ovs`, which the release workflow does
automatically.
