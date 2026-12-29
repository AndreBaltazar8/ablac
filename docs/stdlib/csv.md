# Read CSV

Import `abla/csv` and [`abla/result`](result.md). For a small file, pass the
text from a [successful read](system.md#files-ablafs) to `csvRows`. One call
checks the entire input before the loop starts. Look up `units` once so
the total stays correct when columns move or the file gains extra columns.
For prices, see [Money in cents](numbers.md#money-in-cents) for an exact total.

Save this as `sales.csv` beside the program and run it from that directory.

```csv file=sales.csv
units,sku,name
2,1001,"Tea, green"
3,1002,Coffee
```

```abla run driver=sales
import "abla/fs"
import "abla/csv"
import "abla/integer"
import "abla/io"
import "abla/result"

fun totalUnits(text: string): Result<int> {
    val table = csvRows(text, header = true) ?? return
    val column = csvColumnIndex(table.header, "units") ?? return
    var total = 0
    var record = 1 // header
    for (row in table.rows) {
        record = record + 1
        val units = row[column].parseInt() ?? return failed<int>("sales.units", "Record $record, units: expected a signed 64-bit integer")
        total = total.addChecked(units) ?? return failed<int>("sales.overflow", "Record $record, units: total is out of range")
    }
    Ok(total)
}

fun main: int {
    val file = Path("sales.csv").readTextResult()
    if (!file.succeeded) {
        val reason = file.errorMessage()
        eprintln("sales.csv: " + if (reason == "") "read failed" else reason)
        return 1
    }
    val total = totalUnits(file.text)
    when (total) {
        is Ok<int> -> { println("units: ${total.value}"); return 0 }
        is Err<int> -> {
            val reason = total.error.message
            eprintln("sales.csv: " + if (reason == "") "invalid data" else reason)
            return 1
        }
    }
}
```

This prints `units: 5`. File and data errors go to standard error and exit
with status 1. Change the second data row's units to `?` and run again.
You'll see `sales.csv: Record 3, units: expected a signed 64-bit integer`.
Count records even when a quoted field contains a newline. To name the physical line of a bad cell, use
[`csvReader`](#paste-csv-into-the-playground) and `reader.rowLine()`. A quoted
newline can put the next record several lines down. For output, see
[Align a table](text.md#align-a-table).

`csvRows(text: string, header: bool = false): Result<CsvTable>` returns a
table with `rows: array<array<string>>` and `header: array<string>?`. By
default every record is data and the header is null. With `header = true`
the first record goes into `header`, preserving order, empty names and
duplicates. A header alone gives an empty data array.

Pass the whole input to `csvRows`. Splitting it into lines first breaks a
quoted field containing a newline. If leading and trailing spaces are unwanted, trim the
fields **after** parsing, then write each row with [`csvRecord`](#write-one-record).

```abla
import "abla/csv"
import "abla/io"
import "abla/result"
import "abla/text"

fun main: int {
    val parsed = csvRows(" A ,\"say \"\"hi\"\", then\nbye\"\r\n B , done ")
    if (parsed is Err) {
        eprintln(parsed.error.message)
        return 1
    }
    for (row in parsed.value.rows) {
        val fields: array<string> = []
        for (field in row) fields.append(field.trim())
        println(csvRecord(fields))
    }
    0
}
// output:
// A,"say ""hi"", then
// bye"
// B,done
```

CSV preserves bytes that are invalid UTF-8. When converting a field to
[JSON](../json.md), validate it first. An invalid string value would
otherwise be written as `null`.

```abla
import "abla/csv"
import "abla/io"
import "abla/result"
import "abla/text"

fun main {
    val row = csvRows("1,\xff").unwrap().rows[0]
    if (!row[1].isValidUtf8()) println("Invalid UTF-8 in field 2")
}
// output:
// Invalid UTF-8 in field 2
```

## Write one record

`csvRecord(fields)` returns one record without a line ending. Use `println`
for LF or append `"\r\n"` for CRLF. Fields with a comma, double quote, CR or LF
are quoted, and each inner quote is doubled. A leading UTF-8 BOM in the first
field is quoted so that reading the record preserves it. An empty array
produces no record (`""`). A single empty field produces two quote characters.

```abla
import "abla/csv"
import "abla/io"

fun main {
    println(csvRecord(["group", "total"]))
    println(csvRecord(["Tea, green", "3"]))
}
// output:
// group,total
// "Tea, green",3
```

## Find a column by name

`csvColumnIndex(header: array<string>?, name: string): Result<int>` takes
`table.header` or `reader.header` and returns a zero-based index. Names
match exactly, including case and spaces. Empty names work too. Only
duplicates of the requested name make the lookup ambiguous.

On failure, `error.detail` is the requested name.

| Code | Meaning |
|---|---|
| `csv.noHeader` | The header is null. Open the CSV with `header = true`. |
| `csv.missingColumn` | No field in the header matches the name. |
| `csv.duplicateColumn` | More than one field matches the name. |

## Paste CSV into the playground

Paste the following into the playground’s **Standard input** pane, then
run the program below. It prints `units: 5`. The first product name spans
two lines, so reading one line per row would give the wrong answer.

```csv
name,units
"Tea 🍵
green",2
Coffee,3
```

```abla build
import "abla/csv"
import "abla/integer"
import "abla/io"
import "abla/io/stdin"
import "abla/result"

fun sumUnits(): Result<int> {
    val text = readStdin() ?? return
    var reader = csvReader(text, header = true) ?? return
    val column = csvColumnIndex(reader.header, "units") ?? return
    var total = 0
    while (true) {
        val next = reader.nextRow() ?? return
        val row = next ?? break
        val units = row[column].parseInt() ?? return failed<int>(
            "sales.units", "Expected a signed 64-bit integer in the row starting on line ${reader.rowLine()}"
        )
        total = total.addChecked(units) ?? return failed<int>("sales.overflow", "Unit total is out of range")
    }
    Ok(total)
}

fun main: int {
    val total = sumUnits()
    when (total) {
        is Ok<int> -> {
            println("units: ${total.value}")
            0
        }
        is Err<int> -> {
            val error = total.error
            if (error.code == "stdin.tooLarge") {
                println("Input exceeds ${error.detail} bytes. For larger files, use csvFile locally.")
            } else println(error.message)
            1
        }
    }
}
```

[readStdin](system.md#whole-standard-input) reads up to 1 MiB by default.
The browser converts pasted line endings to LF, including those inside
quoted fields. For the original bytes, save the program as `main.ab` and
run `ablac run main.ab < sales.csv` locally.

## Stream rows from a file

For a large local file, import `abla/csv/file`. The reader keeps a window
of bytes and the unfinished record. Memory use depends on the largest
record and the rows you keep. A quoted field can span many reads.

Save this as `people.csv` beside `main.ab` and run `ablac run main.ab` from
that directory. This example needs local file access. In the browser
playground, [paste the CSV into standard input](#paste-csv-into-the-playground).
Ada's note spans two lines but belongs to one row.

```csv file=people.csv
name,note
Ada,"first
second"
Bo,ok
```

```abla
import "abla/csv/file"
import "abla/fs"
import "abla/io"
import "abla/result"

fun countRows(path: Path): Result<int> {
    val opened = csvFile(path)
    var reader = when (opened) {
        is ResourceOk<CsvFileReader> -> move(opened.value)
        is ResourceErr<CsvFileReader> -> return Err<int>(opened.error)
        else -> return failed<int>("unexpected", "Unknown file result")
    }
    val header = reader.readHeader() ?? return
    var count = 0
    while (true) {
        val next = reader.nextRow() ?? return
        val row = next ?? break
        count += 1
    }
    Ok(count)
}

fun main {
    val count = countRows(Path("people.csv"))
    when (count) {
        is Ok<int> -> println("rows: ${count.value}")
        is Err<int> -> println("${count.error.message} (${count.error.detail})")
    }
}
// output:
// rows: 2
```

`csvFile(path)` returns a [`ResourceResult<CsvFileReader>`](result.md#a-resource-as-the-value).
Bind the reader with `when`. The success arm moves ownership to `reader`,
which closes the file when `countRows` exits, even on an early return.
The other arms return a failure before the loop starts.

The opener follows symbolic links and accepts regular files only.
A bare name like `people.csv` is relative to the working directory.
On WASI, [grant the guest a working directory](../targets.md) and allow
`fd_filestat_get`. A host that refuses the check gives `csv.open`.
To refuse a link at the file name,
use `SecureDirectory.openRegularFile` from `abla/fs/secure` and pass the
handle to `CsvFileReader(move(file))`.

Call `readHeader()` once before reading rows to get the column names, or
skip it to treat the first row as data. Each `nextRow()` returns a
`Result<array<string>?>`. The first `?? return` in the loop propagates an
error. The second step, `?? break`, stops on `Ok(null)` at end of input.
End and failure persist across calls. No failed record yields a partial row.

| Code | Meaning |
|---|---|
| `csv.open` | The message gives the reason, such as a missing file or permission denied. The detail gives the path. |
| `csv.read` | The file read failed. Complete buffered records are returned first. |
| `csv.headerOrder` | A read already started. This call consumes no record. |

## Read one row at a time

For text already in memory, `csvReader(text: string, header: bool = false):
Result<CsvReader>` retains the input string and reads only the optional
header when opened. Its `header` works like the table's. Its `nextRow()`
has the same result and error behavior as the file reader. Both readers
let you keep a row after advancing.

On both readers, `errorLine()` and `errorColumn()` give the one-based
physical line and byte column in the error message. They return zero
without a located failure, including when a file read fails. A quoted
field may span several physical lines within a single logical row.

On both readers, `rowLine()` gives the first physical line of the last
data row returned by `nextRow()`, counting from 1. In the playground
example, the tea row starts on line 2 and the coffee row on line 4.
Before the first data row, even after reading a header, `rowLine()`
returns 0. End of input and failed reads leave it unchanged.

## Records and fields

The reader follows [RFC 4180](https://www.rfc-editor.org/rfc/rfc4180.html#section-2)
with LF accepted alongside CRLF and non-ASCII bytes preserved. It skips
one UTF-8 BOM (`EF BB BF`) at the very start, as written by Excel's CSV UTF-8
export. It preserves all other bytes in field values, including spaces.
A quoted field can contain commas, CR and LF. Inside quotes, `""` means
one literal quote.

The first record sets the field count, including when it is a header.
A trailing comma adds an empty field. Empty input has no rows. A blank
record has one empty field. The last record can end at EOF or with a
line ending, which adds no extra row. The separator is always a comma.

## Failures

Branch on `error.code`. Parse errors give the physical line and byte column,
counted from 1 after the optional BOM. CRLF counts as one line break, even
inside a field. The detail gives the logical row and field, also from 1,
including the header. For example, `a,b\n1` fails at line 2, column 2
with detail `row 2, field 2`.

| Code | Location |
|---|---|
| `csv.header` | Start of empty input when a header was requested |
| `csv.quote` | Quote inside an unquoted field |
| `csv.unclosed` | Opening quote of an unfinished field |
| `csv.afterQuote` | Unexpected byte after a closing quote |
| `csv.cr` | Bare CR outside quotes |
| `csv.width` | First extra field, or the end of a record missing a field |
