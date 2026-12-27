# Hello, Abla

`fun main` is the entry point. `import "abla/io"` makes `println` available;
printing is a library operation. Abla infers the result of `main` from its last
expression. Here `println` returns `void`, so the program exits with status 0.
A final call that returns an `int` sets the exit status to that number.
Write `fun main: void` to discard the result of that call.

Save the example as `hello.ab`, then run `ablac run hello.ab`. Or build it with
`ablac build hello.ab -o hello` and run `./hello` on Linux or macOS.
On Windows, build with `ablac build hello.ab -o hello.exe` and run
`.\hello.exe` in PowerShell.

While editing, try `ablac run --built --fast hello.ab` for a quick
build and run. If you run `ablac run hello.ab` twice
without an edit, the second run can reuse the [cached program](../toolchain.md).

The `// output:` comments state exactly what the example prints. They are also
the documentation tests' expected output, not extra instructions to execute.
See [programs](../language.md#programs) and [I/O modules](../standard-library.md).

[Runnable source](../../tests/cases/tour/01-hello.ab):

```abla run source=../../tests/cases/tour/01-hello.ab
import "abla/io"

fun main {
    println("Hello, Abla!")
}
// output:
// Hello, Abla!
```

[Previous](00-install.md) · [Tour](README.md) · [Next](02-values.md)
