# Migrating to v0.2.92

If you are upgrading from v0.2.90 or earlier, also read the
[v0.2.91 migration guide](migrating-to-v0.2.91.md).

## A region value can no longer escape through a captured variable

A `noescape` callback may not keep its argument after the call. Earlier
releases refused a direct store, but accepted the same store when the
callback passed its argument to another function that kept it through a
variable the callback captured:

```abla fragment
fun forward(var router: Router, request: Request): string {
    router.log.append(request)   // keeps the request
    request.path
}

fun serve(var router: Router): int = run({ request: Request -> forward(router, request) })
```

If `run` evaluates the callback inside a `region { }`, the request is freed
when the region ends while `router.log` still holds it. v0.2.92 refuses this
with `region.escape`, through methods, nested calls and stored closures as
well as direct calls.

To fix it, keep a copy that does not belong to the region (copy the fields
you need into a new value made outside the region), or keep the data in the
region's owner rather than in a captured receiver. Callbacks that only read
their argument are unaffected. None of the programs in the projects the
compiler is tested against needed a change.

## Call a compile function you name at the top level

A top-level `#f` that names a compile function without calling it is now an
error. It used to be accepted and did nothing. Write `#f()` to run it,
placing any required arguments inside the parentheses.

## Editor analysis uses checked incremental typing by default

When `ABLA_ANALYSIS_INCREMENTAL_TYPING` is not set, the analysis service now
rechecks only the edited body and reuses checked results elsewhere (mode 2),
which makes completion, hover and definition several times faster. Replies
match full typing. To restore the earlier behaviour, set it to `1`. To force
full typing on every edit, set it to `0`.
