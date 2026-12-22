### Check: less code (`kind: "reuse"`)

Look at everything the diff ADDS: a function, helper, component, type, validator, script, config block, parameter or branch. Ask whether the PR would do the same job without it, or with less. Report code that:

- **repeats what exists**, or that existing code could cover with a small extension (a parameter, one more branch). Search the checkout by name, concept and call shape, and name the existing code as `path:line`.
- **nothing uses**: search for its callers first, including string and generated references such as `api.module.fn`, and framework entry points.
- **nobody asked for**: an option with one value, an abstraction with one caller, a fallback, retry or default for a case that cannot happen or that hides an error.
- **could be much shorter** with the same behaviour and still easy to read.

Every finding shows the smaller version in its `body`: what to delete, or the shorter code (a `P2` is posted without its `suggestion`). If you cannot show it, do not report it. Leave alone checks that guard money, security or outside data, and two pieces that only look alike but do different jobs. Never ask for a new shared abstraction that would have one caller.

`P1` when two copies of the same job must now be kept in step, or when added code is never used; otherwise `P2`.
