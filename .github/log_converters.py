"""Rewrite each converting constructor of fixed tree to log arguments that conversion changes, with caller frames."""
import pathlib
import re
import sys

LINE = re.compile(r'^(?P<owner>[A-Za-z_][\w.]*)\((?P<signature>[^)]*)\)::(?P=owner) = (?P=owner)\((?P<values>.*Base\.convert\(.*)\)$')
count = 0
for path in pathlib.Path(sys.argv[1]).rglob('*.jl'):
    lines = path.read_text().split('\n')
    for index, line in enumerate(lines):
        match = LINE.match(line)
        if match is None:
            continue
        owner, signature, values = match['owner'], match['signature'], match['values']
        names = [part.rsplit('::', 1)[0] for part in signature.split(', ')]
        given = '(' + ', '.join(names) + ',)'
        report = (f'Base.open(io -> Base.println(io, "CONVERTER {owner} ", [(i, Base.typeof(o)) for (i, (o, c)) in '
                  f'Base.enumerate(Base.zip({given}, var"#probe_converted")) if o !== c], " AT ", Base.join(Base.string.(var"#probe_frames"[1:Base.min(8, '
                  f'Base.length(var"#probe_frames"))]), " <- ")), Base.get(Base.ENV, "CONVERTER_LOG", "/dev/null"), "a")')
        lines[index] = (f'{owner}({signature})::{owner} = (local var"#probe_converted" = ({values},); local var"#probe_frames" = Base.stacktrace(); '
                        f'{report}; {owner}(var"#probe_converted"...))')
        count += 1
    path.write_text('\n'.join(lines))
print(f'CONVERTERS-LOGGED {count}')
