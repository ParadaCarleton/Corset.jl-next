"""
`lost-narrowing` (F107): type test in `&&` or `||` chain narrows variable inside chain only.

## Description
Reports type test (`x isa T`, `x !== nothing`, `!isnothing(x)`) in `&&` or `||` chain whose value guards code, when
code after guard reads variable as wider type. Guards: `(a && b) || return`, `(a || b) && continue`,
`if !(a && b) return end`.

## Rationale
Lowering stores chain value before guard branches on it. Inference narrows variable on branch of type test only, so
after guard, `x` is `Any` again. Each read dispatches at run time, and method that loads later can invalidate code.

## Example
```julia
function head_args(x)
    (x isa Expr && x.head === :call) || return nothing
    return x.args
end
```

## Alternative
```julia
function head_args(x)
    if !(x isa Expr) || !(x.head === :call)
        return nothing
    end
    return x.args
end
```

## Limitations
Rule sees methods inference reaches. Typed code proves loss when test is not constant and read after guard has wider type.
Lowering branches directly on `||` chain and `if a && b`, so they keep narrowing.
Condition stored in variable (`ok = a || b`) loses narrowing.
Fix writes `if` block with `||` chain of negated terms. Guard must be own statement with unused value.
Exit must leave block: `return`, `continue`, `break`, `throw`, `error` or `rethrow`.
Fix is `manual` for other guards, and for guard with comment inside.
Fix adds and removes `!`. In Base, `!` gives `Bool` for `Bool` alone; fix is `likely` when loaded package adds method.
"""
module LostNarrowing

using ...Facts

const NAME = Symbol("lost-narrowing")

"""Findings for each type test whose narrowing guard chain drops."""
function findings(facts::FactSet)::Vector{Finding}
    inference = facts.inference
    # Package method can give `Bool` for `!flag` of its own type: branch on `flag` itself throws there.
    plain_negation = Facts.reaches_base(Tuple{typeof(!),Any}, facts.package.world)
    return map(inference.narrowings) do lost
        fix =
            isnothing(lost.split) ?
            manual_fix(
                "move type test of `$(lost.variable)` to guard of its own, before chain"
            ) :
            Fix(
                "write guard as `if` block that branches on each term",
                [Edit(lost.guard, lost.split)],
                plain_negation ? Tier.safe : Tier.likely,
            )
        return Finding(
            NAME,
            :lost_narrowing,
            Confidence.definite,
            "`$(lost.chain)` chain drops narrowing of `$(lost.variable)` to `$(lost.narrowed)`",
            Label(lost.test, "narrows `$(lost.variable)` inside chain only"),
            [Label(lost.read, "reads `$(lost.variable)` as `$(lost.found)`")],
            "lowering stores chain value before guard branches, so code after guard reads `$(lost.variable)` as `$(lost.found)` and dispatches at run time",
            fix,
        )
    end
end

const ENTRY = RuleEntry(NAME, Group.performance, [107], Stage.inference, findings)

end
