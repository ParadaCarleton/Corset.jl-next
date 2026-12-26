"""Dependency fixture: public accessor hands out private global."""
module StoreCases

"""Entries that `entries` returns; binding is private."""
const ENTRIES = Int[]

"""Entries vector itself: caller holds private global."""
entries()::Vector{Int} = ENTRIES

"""Empty entries: `!` promises write callers see."""
clear!()::Nothing = (empty!(ENTRIES); nothing)

"""Push `value` onto entries in code of caller: expansion names private global."""
macro note(value)
    return :(push!(ENTRIES, $(esc(value))))
end

end
