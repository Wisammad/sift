### Check: reuse what exists (`kind: "reuse"`)

Look at what the diff ADDS: a function, helper, component, type, validator, script or config block. Search the checkout for code that already does that job, by its name, its concept and its call shape. Report when the new code repeats it, or when the existing code could take this case with a small extension (a parameter, an option, one more branch) instead of a second near-copy.

Name the existing code as `path:line` in the body and say what to extend. Do not report two pieces that only look alike but do different jobs, or ask for a shared abstraction that would have one caller.

`P1` when two copies of the same job must now be kept in step, otherwise `P2`.
