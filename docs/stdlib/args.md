# Command lines

`abla/args` reads the command line of a tool: flags, options with a value, positional words, and the usage and help text made from them.
Nothing in it prints or exits: `parse` returns what it found, and the program decides what to show and which status to end with.

```abla
import "abla/args"
import "abla/io"

fun main {
    val cli = Cli("fetch", "Downloads a file.")
    val out = cli.text("-o,--out", "FILE", "where to write", "a.out")
    val retries = cli.number("--retries", "N", "tries before giving up", 3)
    val verbose = cli.flag("-v,--verbose", "say more")
    val urls = cli.positionals("<url>...", 1, 8)
    val parsed = cli.parse(["--retries", "5", "-v", "https://abla.dev/a", "https://abla.dev/b"])
    println("${parsed.ok} ${out.value} ${retries.value} ${verbose.value} ${urls.values.size}")
    println(cli.parse(["--retires", "5", "u"]).message)
    print(cli.help())
}
// output:
// true a.out 5 true 2
// fetch: unknown option --retires (did you mean --retries?)
// usage: fetch [options] <url>...
//
// Downloads a file.
//
// options:
//   -o, --out FILE  where to write (default "a.out")
//   --retries N     tries before giving up (default 3)
//   -v, --verbose   say more
//   -h, --help      show this help
```

Pass `processArguments()` from `abla/process/arguments` directly to `cli.parse`. Its first element is
`processArgument(0)`. The program name belongs to `processExecutable()` and is excluded from the array.

```abla run driver=count
import "abla/args"
import "abla/io"
import "abla/process/arguments"

fun main: int {
    val cli = Cli("count", "Counts the lines of a file.")
    val quiet = cli.flag("-q,--quiet", "print only the number")
    val files = cli.positionals("<file>", 1, 1)
    val parsed = cli.parse(processArguments())
    if (parsed.helpRequested) { print(cli.help()); return 0 }
    if (!parsed.ok) { eprintln(parsed.message); eprintln(cli.usage()); return 2 }
    println(if (quiet.value) files.values[0] else "counting ${files.values[0]}")
    0
}
```

Save the example as `main.ab`. Run `ablac run main.ab -- -q report.txt`
to print `report.txt`. The first `--` ends the compiler options. To pass a
filename starting with a dash, use `ablac run main.ab -- -- -Ada`. The
second `--` ends the program's options.

## Subcommands

Dispatch on argument zero before calling `parse`. Include the command in
the name of its parser so `ledger csv --help` shows the right usage.
Here each command prints the selected input and output paths.

```abla build
import "abla/args"
import "abla/array/slice"
import "abla/io"
import "abla/process/arguments"

fun main: int {
    val usage = "usage: ledger csv FILE | ledger jsonl FILE"
    val name = if (processArgumentCount() == 0) "" else processArgument(0)
    if (name == "--help" || name == "-h") {
        println(usage)
        println("Use ledger COMMAND --help for options.")
        return 0
    }
    if (name != "csv" && name != "jsonl") {
        eprintln(usage)
        return 2
    }
    val cli = Cli("ledger $name", if (name == "csv") "Read CSV." else "Read JSON Lines.")
    val out = cli.text("-o,--out", "FILE", "where to write", "report.csv")
    val files = cli.positionals("FILE", 1, 1)
    val parsed = cli.parse(processArguments().slice(1))
    if (parsed.helpRequested) { print(cli.help()); return 0 }
    if (!parsed.ok) { eprintln(parsed.message); eprintln(cli.usage()); return 2 }
    println("$name ${files.values[0]} -> ${out.value}")
    0
}
```

`ledger csv data.csv --out --help` requests command help. To pass the
literal file name `--help`, write `ledger csv data.csv --out=--help`.

## Declaring

A `Cli` is made with the program's name and a one-line summary. Each declaration returns a handle that holds the default until `parse` has read the command line:

| Declaration | Handle | Reads |
|---|---|---|
| `cli.flag("-v,--verbose", help)` | `CliFlag`: `value` (bool) | a switch with no value |
| `cli.toggle("--fuse", help)` | `CliToggle`: `value`, `given` | `--fuse` or `--no-fuse` (each `--name` gets a `--no-name`) |
| `cli.text("-o,--out", "FILE", help, fallback)` | `CliText`: `value`, `given` | an option with a text value |
| `cli.number("--chunk", "N", help, fallback)` | `CliNumber`: `value`, `given` | an option with a whole-number value |
| `cli.positionals("<model> [ids]", min, max)` | `CliPositionals`: `values` | the words that are no option |

A name is written as it is typed, `-o` or `--out`; several are separated by commas. A name without its dash is reported by `parse`.

## Reading

- An option takes the next word or `--name=value`; the value may start with `-` (`--ctx -1`). A flag or toggle given a value (`--quiet=1`) is an error.
- Unless an option takes it as a value, `--` ends option parsing. Everything after it is positional. `-h` and `--help` are reserved for help before that point.
- A number that is not a whole number that fits an `int`, a missing value, an unknown option, and a count of positionals outside `min` and `max` are errors:
  `parsed.ok` is false and `parsed.message` is one line starting with the program's name. An unknown option near a known one (within two edits) names it:
  `fetch: unknown option --retires (did you mean --retries?)`.
- `parse` starts from the defaults every time: nothing read by an earlier call, or by a call that failed, is left in a handle.
- `-h` or `--help` anywhere before the option terminator is help, whatever else is wrong with the line (so `--tag -h` is help, not a tag named `-h`). The program cannot declare `-h` or `--help` itself.
- A declaration mistake (a name without its dash, `--`, `-h`, a name declared twice, a `--no-name` that another option has) is reported by `parse` as its message, since a declaration cannot stop the program.
- The help says `(default N)` after an option's help, unless that help text already contains the word "default" (write `"context length (default: the prompt plus 8)"` and the help is left as written).
- For [subcommands](#subcommands), select the command before parsing its options. The parser does not support an option given several times as an array (the last one wins), `-abc` bundles of short flags and `-ovalue` (they are unknown options, with a hint: `-ofile` and `-o=file` suggest `-o file`, `-qx` says switches are not combined).

Edge cases, as they behave:

- A negative number as a positional word (`-5`) is an unknown option: write `-- -5`. As the value of an option it is fine: `--ctx -1`, `--ctx=-7`. An option takes the next word whatever it looks like (`-o -q` takes the value `-q`, and `-o --` takes the value `--`). In `-o -- --help` the last word requests help. In `-o -- -- --help` the second `--` ends option parsing and `--help` is positional.
- A number may have a sign (`+5`, `-5`). `" 5"`, `0x10` and `5.0` are "needs a number"; a whole number too large for an `int` is "does not fit a whole number".
- `--tag=` is the empty text with `given` true; `--quiet=` and `--no-fuse=1` are "takes no value". Given twice, an option's last value wins, and `--fuse --no-fuse` is false (given).
- With no `positionals` declared the first word is "unexpected argument"; with too many, the first extra is named; with too few, the message says "expected at least N arguments".
- After the option terminator, another `--` is a positional word. A lone `-` is positional unless an option takes it as its value.
- An unknown option within two edits of a known one suggests it, whatever the case (`--Quiet`); `--bogus` and `-x` get "(see --help)".

In particular, `--config --quiet stock.csv` names a file called `--quiet`.
The parser cannot tell that you forgot a filename. Give the option its
value explicitly with `--config=stock.json --quiet stock.csv`.

```abla
import "abla/args"
import "abla/io"

fun main {
    val cli = Cli("report", "Read a CSV file.")
    val config = cli.text("--config", "FILE", "configuration", "default.json")
    val quiet = cli.flag("--quiet", "omit progress")
    val files = cli.positionals("FILE", 1, 1)
    if (cli.parse(["--config", "--quiet", "stock.csv"]).ok)
        println("${config.value} ${quiet.value}")
    if (cli.parse(["--config=stock.json", "--quiet", "stock.csv"]).ok)
        println("${config.value} ${quiet.value}")
}
// output:
// --quiet false
// stock.json true
```

`cli.usage()` is the usage line, and `cli.help()` the usage line, the summary and a table of every option (in the order declared) with its value name, help and default.
