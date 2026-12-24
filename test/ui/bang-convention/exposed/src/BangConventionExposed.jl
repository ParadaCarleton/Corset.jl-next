#! format: off
"""UI case: result holds non-const binding, which may hold any global's object, so private write needs `!`."""
module BangConventionExposed

"""Vector that `keep` fills; binding is private."""
const KEPT = Int[]

"""Non-const binding: holds `KEPT` now, any object later."""
latest = KEPT

"""Object that `latest` holds now."""
latest_entries() = latest

# Result holds non-const binding: privacy of `KEPT` cannot be shown.
keep(x::Int) = (push!(KEPT, x); nothing)

# Assignment to bits binding changes no object that result can hold: no finding.
global calls::Int = 0
count_call() = (global calls += 1; nothing)

end
