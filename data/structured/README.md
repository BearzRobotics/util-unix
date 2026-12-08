# Description files

The format is the one util-core uses.

One per command whose output is records, or that takes records; installed as
`share/structured/NAME.json`. A shell reads them to know how to ask a program
for JSON, so that it needs no wrapper scripts and no list of its own.

| Key | Meaning |
|---|---|
| `version` | of this format; 1 |
| `command` | the program's name |
| `identify` | strings that its `--help` must all contain; otherwise this file describes some other program of that name, or an older one (GNU `chmod` has no `--json-in`) |
| `json_args` | add these to get JSON output; absent when there is none |
| `json_args_at` | `"end"` when they must follow the other arguments (`find`); default is before the operands |
| `json_in_args` | add these to give it records on standard input; absent when it takes none |
| `json_in_needs` | options the caller must also give (`cp -t DIR`) |
| `path_key` | the key that names a record's file |
| `columns` | what to show in a table, in order |
| `types` | `bytes`, `epoch_seconds` or `percent`, for display |
| `shape` | `"map"`: one object from name to value, not records |

Output is one object per line, or one array. A record with `"total": true` is a
sum and names no file. Keys with `_bytes` carry a name that is not UTF-8
(docs/decisions/0007-json-output.md).

A reader should take these only from the system's data directory and the user's
own: a description adds arguments to a command.
