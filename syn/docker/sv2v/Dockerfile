# sv2v for the synthesis (syn/synth.sh): release 0.0.13 of github.com/zachjs/sv2v, the Linux program of the release.
# That program is for x86, so the image is one as well; on ARM Docker runs it in its emulation of x86.
# make -C syn tools builds it as tessara-rv64-sv2v.
FROM --platform=linux/amd64 debian:trixie-slim AS get
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL -o /sv2v.zip https://github.com/zachjs/sv2v/releases/download/v0.0.13/sv2v-Linux.zip \
 && echo "552799a1d76cd177b9b4cc63a3e77823a3d2a6eb4ec006569288abeff28e1ff8  /sv2v.zip" | sha256sum -c - \
 && unzip -j /sv2v.zip sv2v-Linux/sv2v sv2v-Linux/LICENSE sv2v-Linux/NOTICE -d /sv2v

FROM --platform=linux/amd64 debian:trixie-slim
COPY --from=get /sv2v/sv2v /usr/local/bin/sv2v
COPY --from=get /sv2v/LICENSE /sv2v/NOTICE /usr/share/doc/sv2v/
