# Real Claude Code behind a fake Messages API, for tests/roles/claude_code/smart-compact-e2e.sh.
# Only the build reaches the network (apt and Claude Code's installer); the scenarios run with
# --network none and the repo mounted read-only, so the role's files are installed per run.
FROM ubuntu:24.04
ARG CC_VERSION=2.1.353
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq \
 && apt-get install -y -qq curl ca-certificates tmux screen python3 jq procps locales git less >/dev/null \
 && locale-gen en_US.UTF-8 >/dev/null
RUN userdel -r ubuntu 2>/dev/null; useradd -m -u 1000 -s /bin/bash tim
USER tim
WORKDIR /home/tim
ENV LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 TERM=xterm-256color
RUN curl -fsSL https://claude.ai/install.sh | bash -s "$CC_VERSION" \
 && /home/tim/.local/bin/claude --version | grep -qF "$CC_VERSION"
ENV PATH=/home/tim/.local/bin:$PATH CC_VERSION=$CC_VERSION
CMD ["sleep", "infinity"]
