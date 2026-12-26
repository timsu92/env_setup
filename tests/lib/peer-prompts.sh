# Sourced by the smart compact tests: the prompts another Claude Code session causes, as UserPromptSubmit gets them
# (captured from Claude Code 2.1.358, idle and busy alike; the transcript puts a line before the tag, the hook input
# does not).
# PEER_MESSAGE: what another session sent with SendMessage
PEER_MESSAGE=$'<cross-session-message from="uds:/tmp/cc-socks/577.sock" from-name="work-32" from-mode="prompting">\nREPORT one is done\n</cross-session-message>'
# PEER_NOTICE: what became of a message this session sent
PEER_NOTICE='[Cross-session delivery notice] Your message to another session was held by that session (recipient: uds:/tmp/cc-socks/76.sock). NOT delivered: its Claude has not seen it.'
