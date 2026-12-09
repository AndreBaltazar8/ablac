# Migrating import ambiguity checks

The compiler resolves an unqualified name where it is used. Importing two
modules with overlapping names is allowed. Functions that share a name can
overload across imports, and their argument lists determine which declaration
a call uses. The same rules apply to names passed on by `export import`.

Existing import aliases still select the same modules. If a use reports
`E_IMPORT_UNQUALIFIED_AMBIGUOUS`, the diagnostic names the modules. Add an
alias to the intended import and qualify the name through it.

Scripts that rely on rejecting overlapping imports before any use can pass
`--strict-imports=error` to keep that check.
