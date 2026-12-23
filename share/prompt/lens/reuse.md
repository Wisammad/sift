### Check: less code (`kind: "reuse"`)

Look at everything the diff ADDS: a function, helper, component, type, validator, script, config block, parameter or branch. Ask whether the PR would do the same job without it, or with less. Report code that:

- **repeats what exists**, or that existing code could cover with a small extension (a parameter, one more branch). Search the checkout by name, concept and call shape, and name the existing code as `path:line`. A PR that makes the same edit in several copies is this case too, even when the copies are older than the PR: name every copy and where the one shared version belongs.
- **nothing uses**: search for its callers first, including string and generated references such as `api.module.fn`, and framework entry points.
- **nobody asked for**: an option with one value, an abstraction with one caller, a fallback, retry or default for a case that cannot happen or that hides an error.
- **could be much shorter** with the same behaviour and still easy to read.

Every finding shows the smaller version in its `body`: what to delete, or the shorter code (a `P2` is posted without its `suggestion`). If you cannot show it, do not report it. Leave alone checks that guard money, security or outside data, and two pieces that only look alike but do different jobs. Never ask for a new shared abstraction that would have one caller.

`P0` when it repeats what exists: two copies of one job never merge, however small they are and whoever wrote the first one. If you can name existing code that already does it, it is a repeat, not merely shorter. `P0` too when nothing uses the added code or nobody asked for it. `P2` when it could only be shorter.
