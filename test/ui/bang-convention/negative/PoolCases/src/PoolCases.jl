"""Dependency fixture: lazy init of private state, as CUDA `totalmem` starts pool cleanup task on first call."""
module PoolCases

"""Whether `memory` started cleanup: neither public nor returned."""
const STARTED = Ref(false)

"""Device memory in bytes; first call starts cleanup."""
function memory()::Int
    STARTED[] || (STARTED[] = true)
    return 1 << 30
end

end
