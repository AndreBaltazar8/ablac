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

In a program, pass the process arguments (`processArgumentCount()` and `processArgument(i)` of `abla/process/arguments`) as the array, and end with
`if (parsed.helpRequested) { print(cli.help()); return 0 }` and `if (!parsed.ok) { println(parsed.message); println(cli.usage()); return 2 }`.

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
- `--` ends the options (what follows is positional), and a lone `-` is a positional. `-h` and `--help` give `helpRequested`, unless the program declares them.
- A number that is not a whole number that fits an `int`, a missing value, an unknown option, and a count of positionals outside `min` and `max` are errors:
  `parsed.ok` is false and `parsed.message` is one line starting with the program's name. An unknown option near a known one (within two edits) names it:
  `fetch: unknown option --retires (did you mean --retries?)`.
- Not supported: subcommands, an option given several times as an array (the last one wins), `-abc` bundles of short flags and `-ovalue`.

`cli.usage()` is the usage line, and `cli.help()` the usage line, the summary and a table of every option (in the order declared) with its value name, help and default.
