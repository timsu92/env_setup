# Sourced by the smart compact tests: the prompts another Claude Code session causes, as UserPromptSubmit gets them:
# the tag comes first (only the transcript has a line before it).
PEER_MESSAGE=$'<cross-session-message from="uds:/tmp/cc-socks/577.sock" from-name="work-32" from-mode="prompting">\nREPORT one is done\n</cross-session-message>'
PEER_NOTICE='[Cross-session delivery notice] Your message to another session was held by that session (recipient: uds:/tmp/cc-socks/76.sock). NOT delivered: its Claude has not seen it.'
# drafts of the user's that start like each prompt Claude Code submits itself
HANDBACK_DRAFTS=('<agent-message from="x"> why' '<task-notification> why' '<cross-session-message from="x"> why' '[Cross-session delivery notice] why')
