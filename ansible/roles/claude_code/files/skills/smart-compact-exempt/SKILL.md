---
name: smart-compact-exempt
description: Exempt this session from the round of account switches that is on: the other sessions' switch no longer waits for this one to compact; with no round on it has no effect
disable-model-invocation: true
---
<!-- smart-compact:exempt -->

The user ran /smart-compact-exempt. A hook has already recorded it, so there is nothing to do except acknowledge it. Reply with one sentence, in the language the user has been using, saying that this session will not be waited for in the current round of account switches (and that the command has no effect when no round is on). Do not call any tool.
