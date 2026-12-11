# LOCALREGISTRY is an optional prefix (include the trailing slash, e.g.
# "myregistry.example.com/dockerhub/") pointing at a cached/mirrored copy of
# the base image, so the build doesn't have to pull alpine from Docker Hub.
ARG LOCALREGISTRY

FROM ${LOCALREGISTRY}alpine:latest AS base

ARG VERSION
ARG TARGETOS
ARG TARGETARCH
ARG BUILDDATE

LABEL org.opencontainers.image.base.name="docker.io/library/alpine:latest"
LABEL org.opencontainers.image.created="$BUILDDATE"
LABEL org.opencontainers.image.authors="Michael Poore (https://mpoore.io)"
LABEL org.opencontainers.image.url="https://github.com/mpoore/packer-ci"
LABEL org.opencontainers.image.documentation="https://github.com/mpoore/packer-ci"
LABEL org.opencontainers.image.source="https://github.com/mpoore/packer-ci"
LABEL org.opencontainers.image.version="$VERSION"
LABEL org.opencontainers.image.vendor="mpoore.io"
LABEL org.opencontainers.image.licenses="Apache-2.0 AND BSL-1.1 AND MPL-2.0"
LABEL org.opencontainers.image.title="Packer Image Builder"
LABEL org.opencontainers.image.description="HashiCorp Packer packaged with some plugins, by mpoore.io."
LABEL io.mpoore.packer-ci.packer.version="$VERSION"

# Update packages and install new ones
RUN <<EOF
apk update -q
apk add -q --no-cache unzip git curl tar bind-tools coreutils xorriso jq openssl ca-certificates bash
update-ca-certificates
EOF

# Add version file and plugins file
ADD VERSION .
ADD PLUGINS .

FROM base AS packer

# Shared curl options for all downloads below:
# --retry-all-errors   retry on any failure (connection resets, partial
#                      transfers, etc.), not just timeouts and 408/429/5xx
# --speed-limit/-time  abort an attempt only if it stalls (<1 KB/s for 60s),
#                      rather than a hard per-attempt time cap that kills
#                      slow-but-progressing downloads of larger plugins
ENV CURL_OPTS="-fsSL --connect-timeout 30 --speed-limit 1024 --speed-time 60 --retry 10 --retry-delay 10 --retry-all-errors"

# Install Packer, verifying the zip against HashiCorp's published SHA256SUMS
RUN <<"EOF"
set -e
zip="packer_${VERSION}_${TARGETOS}_${TARGETARCH}.zip"
echo "Fetching Packer ${VERSION} for ${TARGETOS}/${TARGETARCH}..."
curl $CURL_OPTS -o "$zip" "https://releases.hashicorp.com/packer/${VERSION}/${zip}"
curl $CURL_OPTS -o packer_SHA256SUMS "https://releases.hashicorp.com/packer/${VERSION}/packer_${VERSION}_SHA256SUMS"
grep " ${zip}\$" packer_SHA256SUMS | sha256sum -c -
unzip -o "$zip" -d /usr/local/bin
rm -f "$zip" packer_SHA256SUMS
EOF

# Install Packer plugins directly from their source repositories. Packer 1.7+
# no longer discovers plugin binaries from $PATH - they must be registered
# under the namespaced plugins directory with a matching SHA256SUM file, which
# `packer plugins install --path` generates for us from the downloaded binary.
# Each zip is verified against the release's published _SHA256SUMS file, so a
# truncated or corrupted download fails here with a clear error.
# `set -e` ensures a failed download/verify/install aborts the build instead of
# silently producing (and later pushing) an image missing a plugin.
RUN <<"EOF"
set -e
mkdir -p /tmp/plugin-extract
jq -c '.plugins[]' PLUGINS > /tmp/plugins.jsonl
while read -r i; do
  name=$(echo "$i" | jq -r '.name')
  version=$(echo "$i" | jq -r '.version')
  source=$(echo "$i" | jq -r '.source')
  shortname=$(echo "$name" | sed 's/^packer-plugin-//')
  hostnamespace=$(echo "$source" | sed -e 's#https://##' -e "s#/${name}\$##")
  base="${name}_${version}_x5.0_${TARGETOS}_${TARGETARCH}"
  sums="${name}_${version}_SHA256SUMS"
  echo "Fetching ${name} ${version} for ${TARGETOS}/${TARGETARCH}..."
  curl $CURL_OPTS -o "${base}.zip" "${source}/releases/download/${version}/${base}.zip"
  curl $CURL_OPTS -o "${sums}" "${source}/releases/download/${version}/${sums}"
  grep " ${base}.zip\$" "${sums}" | sha256sum -c -
  unzip -o "${base}.zip" -d /tmp/plugin-extract
  packer plugins install --path "/tmp/plugin-extract/${base}" "${hostnamespace}/${shortname}"
  rm -f "${base}.zip" "${sums}"
done < /tmp/plugins.jsonl
rm -rf /tmp/plugin-extract /tmp/plugins.jsonl
EOF

# Copy binary files for Packer and plugins
FROM base
COPY --from=packer /usr/local/bin /usr/local/bin/
COPY --from=packer /root/.config/packer/plugins /root/.config/packer/plugins/

# Append labels for plugins - leave a blank line below!
