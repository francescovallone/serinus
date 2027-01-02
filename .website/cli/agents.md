# `serinus agents`

Downloads version-matched Serinus documentation into `.serinus-docs/` and maintains a compact index inside `AGENTS.md` (and optionally `CLAUDE.md`) so AI coding assistants always reference the exact Serinus version installed in your project.

## Usage

```bash
serinus agents [options]
```

## Options

| Flag | Description |
| --- | --- |
| `--claude` | Also create or update `CLAUDE.md` with the documentation index. |
| `--dry-run` | Preview which docs would be fetched and updated without writing files. |

## Example

```bash
serinus agents --claude
```
