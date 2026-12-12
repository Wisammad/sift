-- A CodeGraph db in miniature: only the columns Sift reads.
CREATE TABLE nodes(id TEXT PRIMARY KEY, kind TEXT, name TEXT, qualified_name TEXT, file_path TEXT, language TEXT, start_line INT, end_line INT);
CREATE TABLE edges(id INTEGER PRIMARY KEY, source TEXT, target TEXT, kind TEXT, line INT);
INSERT INTO nodes VALUES
 ('f:a','file','a.ts','a.ts','lib/a.ts','ts',1,40),
 ('alpha','function','alpha','alpha','lib/a.ts','ts',1,10),
 ('beta','function','beta','beta','lib/a.ts','ts',12,20),
 ('gamma','function','gamma','gamma','lib/a.ts','ts',22,30),
 ('bcall','function','bcall','bcall','lib/b.ts','ts',1,5),
 ('quoted','function','quoted','quoted','src/it''s.ts','ts',1,5),
 ('f:x','file','x.ts','x.ts','app/x.ts','ts',1,30),
 ('fx','function','fx','fx','app/x.ts','ts',1,20),
 ('f:y','file','y.ts','y.ts','app/y.ts','ts',1,30),
 ('fy','function','fy','fy','app/y.ts','ts',2,9),
 ('fz','function','fz','fz','app/z.ts','ts',1,9),
 ('fw','function','fw','fw','app/w.ts','ts',1,9),
 ('outer','function','outer','outer','lib/n.ts','ts',1,30),
 ('inner','function','inner','inner','lib/n.ts','ts',10,14),
 ('fv','function','fv','fv','app/v.ts','ts',1,9);
INSERT INTO edges(source,target,kind,line) VALUES
 ('fx','alpha','calls',5), ('fx','alpha','calls',9), ('fx','gamma','calls',12),
 ('f:y','alpha','imports',NULL), ('fy','alpha','calls',3),
 ('fz','beta','calls',7),
 ('bcall','alpha','calls',4),
 ('fw','quoted','calls',4),
 ('fv','outer','calls',3);
