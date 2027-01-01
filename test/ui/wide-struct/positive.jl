#! format: off
struct Settings
    field0::Int
    field1::Int
    field2::Int
    field3::Int
    field4::Int
    field5::Int
    field6::Int
    field7::Int
    field8::Int
    field9::Int
    field10::Int
    field11::Int
    field12::Int
    field13::Int
    field14::Int
    field15::Int
end

# `@concrete` field `x <: T` counts as field.
@concrete struct Grid
    field0 <: Real
    field1 <: Real
    field2 <: Real
    field3 <: Real
    field4 <: Real
    field5 <: Real
    field6 <: Real
    field7 <: Real
    field8 <: Real
    field9 <: Real
    field10 <: Real
    field11 <: Real
    field12 <: Real
    field13 <: Real
    field14 <: Real
    field15 <: Real
end
