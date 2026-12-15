Golden transcripts for tests/linux/cost-test.sh (Claude Code's
`~/.claude/projects/<project>/<session>.jsonl` format).

- `alpha.jsonl` + `alpha-agent.jsonl` (its subagent, under
  `sid-alpha/subagents/`): Haiku 4.5 ($1 / $5 per million).
  `msg_a1` is written twice (one line per content block) and counts once:
  $1. `msg_a2`: 466 in + 1000 out + 168000 cache reads at a tenth:
  $0.022266, and the context is 466 + 168000 = 168466 ("168k ctx").
  The sidechain line in the main file is neither priced (unknown model) nor
  the context. The subagent: 2M in, $2. Total $3.022266: "$3.02".
- `beta.jsonl`: Opus 4.7 ($5 / $25), 2M in + 0.8M out: $30, already past
  the $25 warning when the app starts, so nothing is said.
