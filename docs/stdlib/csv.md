# Read CSV

Import `abla/csv` and [`abla/result`](result.md). For a small file, pass the
text from a [successful read](system.md#files-ablafs) to `csvRows`. One call
checks the entire input before the loop starts. Look up `units` once so
the total stays correct when columns move or the file gains extra columns.

```abla
import "abla/csv"
import "abla/io"
import "abla/result"

fun totalUnits(text: string): Result<int> {
    val table = csvRows(text, header = true) ?? return
    val column = csvColumnIndex(table.header, "units") ?? return
    var total = 0
    for (row in table.rows) {
        val units = row[column].parseInt() ?? return failed<int>("sales.units", "Expected a number")
        total = total + units
    }
    Ok(total)
}

fun main {
    val total = totalUnits("units,sku,name\r\n2,1001,\"Tea, green\"\r\n3,1002,Coffee")
    when (total) {
        is Ok<int> -> println("units: ${total.value}")
        is Err<int> -> println(total.error.message)
    }
}
// output:
// units: 5
```

`csvRows(text: string, header: bool = false): Result<CsvTable>` returns a
table with `rows: array<array<string>>` and `header: array<string>?`. By
default every record is data and the header is null. With `header = true`
the first record goes into `header`, preserving order, empty names and
duplicates. A header alone gives an empty data array.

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

## Read one row at a time

`csvReader(text: string, header: bool = false): Result<CsvReader>` holds the
input string and reads only the optional header when opened. Its `header`
works like the table's. Each `nextRow(): Result<array<string>?>` reads one
complete data row. You can keep a row after advancing the reader.

```abla
import "abla/csv"
import "abla/io"
import "abla/result"

fun countFields(text: string): Result<int> {
    var reader = csvReader(text, header = true) ?? return
    var count = 0
    while (true) {
        val next = reader.nextRow() ?? return
        val row = next ?? break
        count = count + row.size
    }
    Ok(count)
}

fun main {
    val count = countFields("name,note\nAda,\"first\nsecond\"\nBo,ok\n")
    when (count) {
        is Ok<int> -> println("fields: ${count.value}")
        is Err<int> -> println("${count.error.message} (${count.error.detail})")
    }
}
// output:
// fields: 4
```

The first `?? return` in the loop propagates a read error. The second
step, `?? break`, stops on `Ok(null)` at end of input. Further calls after
end or failure return the same outcome. A failed record yields no partial
row. The reader needs space for the current record and header in addition
to the input and any rows you keep.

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
