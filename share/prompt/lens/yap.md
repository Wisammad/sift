### Check: too much yap (`kind: "yap"`)

Look only at comments on ADDED lines. Flag a comment that restates the next line, carries history, a ticket id or a date, is commented-out code, or is a banner. A block over two lines is cut to the one line of why.

Keep tool directives (lint and type pragmas), licence and generated-file headers, and the one-line why of a money or security rule or a named workaround.

One finding per file, on its first offending comment, with a `suggestion` when the replacement is clean. `P1` when the project brief lists a rule about comments (topic `comment`), otherwise `P2`.
