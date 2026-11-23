# Cloudflare Mesh Client wrapper image for Home Assistant.
#
# The official cloudflare/mesh image is NOT modified. Two static helper
# binaries (busybox, jq) are copied into /opt/ha because the upstream
# Wolfi-based runtime is not guaranteed to ship a shell, jq or iproute2.
# Pin MESH_IMAGE to a digest (cloudflare/mesh@sha256:...) for reproducible
# builds; Cloudflare documents only the tags latest, latest-amd64, latest-arm64.
ARG BUSYBOX_IMAGE=busybox:1.37.0-musl
ARG JQ_IMAGE=ghcr.io/jqlang/jq:1.7.1
ARG MESH_IMAGE=cloudflare/mesh:latest

FROM ${BUSYBOX_IMAGE} AS bb
RUN mkdir -p /out/bin && cp /bin/busybox /out/bin/busybox && cd /out/bin \
 && for a in sh awk sed grep cat date sleep kill ls ln mkdir rm cp mv head tail tr \
      cut wc id ip ping nslookup nc sha256sum readlink dirname basename sort uniq \
      chmod stat; do ln -s busybox "$a"; done

FROM ${JQ_IMAGE} AS jq

FROM ${MESH_IMAGE}
ARG BUILD_VERSION=1.0.0
ARG BUILD_ARCH=amd64
USER root
COPY --from=bb /out/bin/ /opt/ha/bin/
COPY --from=jq /jq /opt/ha/bin/jq
COPY rootfs/ /
LABEL io.hass.version="${BUILD_VERSION}" io.hass.type="app" io.hass.arch="${BUILD_ARCH}"
ENTRYPOINT ["/opt/ha/bin/sh", "/opt/ha/run.sh"]
CMD []
