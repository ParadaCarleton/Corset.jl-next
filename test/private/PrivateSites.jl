#! format: off
"""Fixture: struct privacy through included files and `;` chains."""
module PrivateSites
# corset: private
module Internal
include("internal_part.jl")
end
module Open
include("open_part.jl")
end
# corset: private
struct Semi end; struct After end
# Module from `@eval` with interpolated name has no `module` form of its name.
for name in (:Generated,)
    @eval module $name end
end
end
