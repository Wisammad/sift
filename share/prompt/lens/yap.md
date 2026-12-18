### Check: too much yap (`kind: "yap"`)

Look at every comment on ADDED lines. The default is to cut it: about 99 in 100 comments should not exist. Keep one only when it is absolutely necessary, meaning the code cannot say it and a reader would get it wrong without it: a workaround for a named bug, a money or security invariant, a constraint that comes from outside the code. Keep tool directives (lint and type pragmas) and licence or generated-file headers. A kept comment is one line, except a tool directive or a licence or generated-file header, which stay as written.

Everything else is a finding: a comment that restates or narrates the code, a docstring or header that repeats the name and arguments (unless the program reads it, such as `--help` text from `__doc__`), history, a ticket id or a date, commented-out code, a banner, any other block of more than one line. A file already full of comments is no reason to keep a new one.

A docstring that is a body's only statement is replaced, not deleted (`pass` in Python). One finding per file, on its first comment to cut, naming every other line to cut in that file as `path:line` in the body, with a `suggestion` when the replacement is clean. `P1`.
