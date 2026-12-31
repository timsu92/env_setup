# Real Claude Code behind a fake Messages API, for tests/roles/claude_code/smart-compact-e2e.sh.
# Only the build reaches the network (apt, PyPI and Claude Code's installer); the scenarios run with
# --network none and the repo mounted read-only, so the role's files are installed per run.
FROM ubuntu:24.04
ARG CC_VERSION=2.1.353
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq \
 && apt-get install -y -qq curl ca-certificates tmux screen python3 jq procps locales git less openssl python3-venv >/dev/null \
 && locale-gen en_US.UTF-8 >/dev/null
# The real cswap and its pin proxy, for the pin scenarios only: not on PATH, the others run a fake cswap.
# smart-compact-e2e.sh and claude-tmux-launcher.sh read CSWAP_VERSION from this line for the image names.
ARG CSWAP_VERSION=1.9.0
RUN python3 -m venv /opt/cswap \
 && /opt/cswap/bin/pip install -q --no-cache-dir "claude-swap[pin]==$CSWAP_VERSION" 'cswap-pin==0.1.457'
# The certificate's hosts must match the --add-host list in smart-compact-e2e.sh
RUN mkdir -p /srv/pki && cd /srv/pki \
 && openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=smart compact e2e root" -keyout ca.key -out ca.pem \
      -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign 2>/dev/null \
 && openssl req -newkey rsa:2048 -nodes -subj "/CN=api.anthropic.com" -keyout leaf.key -out leaf.csr 2>/dev/null \
 && printf '%s\n' subjectAltName=DNS:api.anthropic.com,DNS:platform.claude.com,DNS:console.anthropic.com,DNS:claude.ai,DNS:pypi.org \
      extendedKeyUsage=serverAuth basicConstraints=CA:FALSE authorityKeyIdentifier=keyid > ext \
 && openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 3650 -extfile ext -out leaf.pem 2>/dev/null \
 && cp ca.pem /usr/local/share/ca-certificates/e2e.crt && update-ca-certificates >/dev/null \
 && chmod 644 leaf.key leaf.pem ca.pem
RUN userdel -r ubuntu 2>/dev/null; useradd -m -u 1000 -s /bin/bash tim
USER tim
WORKDIR /home/tim
ENV LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 TERM=xterm-256color
RUN curl -fsSL https://claude.ai/install.sh | bash -s "$CC_VERSION" \
 && /home/tim/.local/bin/claude --version | grep -qF "$CC_VERSION"
ENV PATH=/home/tim/.local/bin:$PATH CC_VERSION=$CC_VERSION
CMD ["sleep", "infinity"]
