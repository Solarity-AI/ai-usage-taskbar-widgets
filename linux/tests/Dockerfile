# Test image: gjs + Pango/cairo + libsoup + common GNOME fonts, and python3 for the local mock usage server.
# BASE=debian:trixie-slim mirrors GNOME Shell 45+ (libsoup 3); BASE=ubuntu:22.04 is GNOME Shell 42's GJS 1.72 /
# GLib 2.72 with libsoup 2.4, the version GNOME Shell 42 loads.
ARG BASE=debian:trixie-slim
FROM ${BASE}
RUN apt-get update \
 && soup=gir1.2-soup-3.0 && if grep -q 'VERSION_ID="22.04"' /etc/os-release; then soup=gir1.2-soup-2.4; fi \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gjs gir1.2-pango-1.0 gir1.2-glib-2.0 "$soup" python3 fonts-cantarell fonts-dejavu-core \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
