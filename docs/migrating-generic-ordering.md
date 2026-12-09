# Migrating to generic ordering

When copies of a generic function differ only in which orderable type
they compare, put the comparison in one `<T: Ordered>` function. Callers
can keep passing the same arguments. A function that orders values by a
caller-supplied key or comparator can keep that API when it needs a
different order at each call site.

For a class with a natural order, import `abla/order` and implement
`Comparable<Self>`, using the class name in place of `Self`. Have
`compareTo(other)` return a negative value, zero, or a positive value.
Return zero for an ordering tie. Equality still follows the class's
usual rules. Use relational tests in a numeric `compareTo` when
subtracting keys could overflow.

Existing user interfaces named `Ordered<T>` preserve their meaning.
See [Generic ordering](language.md#generic-ordering).
