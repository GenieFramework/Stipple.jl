const REVISE_DEBUG_INFO = RefValue(false)

const REACTIVE_REVISION = Threads.Atomic{UInt64}(0)
next_reactive_revision() = Threads.atomic_add!(REACTIVE_REVISION, UInt64(1)) + UInt64(1)

mutable struct ReactiveLock
  lock::ReentrantLock
  revision::UInt64
end
ReactiveLock() = ReactiveLock(ReentrantLock(), next_reactive_revision())

"""
        mutable struct Reactive{T} <: Observables.AbstractObservable{T}

`Reactive` is a the base type for variables that are handled by a model. It is an `AbstractObservable` of which the content is
obtained by appending `[]` after the `Reactive` variable's name.
For convenience, `Reactive` can be abbreviated by `R`.

There are several methods of creating a Reactive variable:
- `r = Reactive(8)`
- `r = Reactive{Float64}(8)`
- `r = Reactive{Float64}(8, READONLY)`
- `r = Reactive{String}("Hello", PRIVATE)`
- `r = Reactive(jsfunction"console.log('Hi')", JSFUNCTION)`
"""
mutable struct Reactive{T} <: Observables.AbstractObservable{T}
  o::Observables.Observable{T}
  r_mode::Int
  no_backend_watcher::Bool
  no_frontend_watcher::Bool
  lock::Union{Nothing, ReactiveLock}

  # Guards `o`'s value and listener list once installed. Every entry point
  # that touches them (getindex/setindex!/on/off/notify, plus the :val/r[!]
  # "silent set" paths) acquires this per-instance lock if present, so
  # concurrent sessions under `server_ws_handler_mode = :threads` — including
  # ones linked only through `synchronize!` to a shared hub — can't corrupt
  # Observables.jl's unlocked internals (a plain Vector of listeners with no
  # thread-safety of its own).
  #
  # Starts as `nothing`: a `Reactive` touched only from its own session's
  # sequential WS message loop is never actually subject to concurrent
  # access, so most fields never need a lock at all and stay at this type's
  # pre-lock performance/memory baseline for their entire lifetime.
  Reactive{T}() where {T} = new{T}(Observable{T}(), PUBLIC, false, false, nothing)
  Reactive{T}(o, no_bw::Bool = false, no_fw::Bool = false) where {T} = new{T}(o, PUBLIC, no_bw, no_fw, nothing)
  Reactive{T}(o, mode::Int, no_bw::Bool = false, no_fw::Bool = false) where {T} = new{T}(o, mode, no_bw, no_fw, nothing)
  # `s` (a source-location string) is accepted for backward compatibility with
  # existing call sites but is no longer stored — it was write-only dead
  # weight from an abandoned validity-check experiment (see git history),
  # never read anywhere even when it was introduced.
  Reactive{T}(o, mode::Int, no_bw::Bool, no_fw::Bool, s::AbstractString) where {T} = new{T}(o, mode, no_bw, no_fw, nothing)
  Reactive{T}(o, mode::Int, updatemode::Int) where {T} = new{T}(o, mode, updatemode & NO_BACKEND_WATCHER != 0, updatemode & NO_FRONTEND_WATCHER != 0,
                                                                 updatemode & LOCKABLE != 0 ? ReactiveLock() : nothing)

  # Construct an Reactive{Any} without runtime dispatch
  Reactive{Any}(@nospecialize(o)) = new{Any}(Observable{Any}(o), PUBLIC, false, false, nothing)
end

"""
    _maybe_lock(f::Function, lock::Union{Nothing, ReactiveLock})

Runs `f()` under `lock` if one is present, otherwise runs it directly. Used
throughout `Reactive`'s methods so an instance without locking enabled
(the overwhelming majority) pays no locking cost at all.
"""
_maybe_lock(f::Function, ::Nothing) = f()
_maybe_lock(f::Function, state::ReactiveLock) = lock(f, state.lock)

function update_revision!(r::Reactive)
  state = getfield(r, :lock)
  state === nothing && return nothing
  state.revision = next_reactive_revision()
end

const REACTIVE_LOCK_INSTALL_LOCK = ReentrantLock()

"""
    enable_locking!(r::Reactive) -> Reactive

Install a lock if needed and return `r`. Call this before `r` becomes
accessible to concurrent tasks; enabling locking while an operation is in
progress does not protect that operation.
"""
function enable_locking!(r::Reactive)
  lock(REACTIVE_LOCK_INSTALL_LOCK) do
    getfield(r, :lock) === nothing && setfield!(r, :lock, ReactiveLock())
  end
  r
end

"""
        mutable struct Reactive{T} <: Observables.AbstractObservable{T}

`Reactive` is a the base type for variables that are handled by a model. It is an `AbstractObservable` of which the content is
obtained by appending `[]` after the `Reactive` variable's name.
For convenience, `Reactive` can be abbreviated by `R`.

There are several methods of creating a Reactive variable:
- `r = Reactive(8)`
- `r = Reactive{Float64}(8)`
- `r = Reactive{Float64}(8, READONLY)`
- `r = Reactive{String}("Hello", PRIVATE)`
- `r = Reactive(jsfunction"console.log('Hi')", JSFUNCTION)`
"""
Reactive(r::T, arg1, args...) where T = convert(Reactive{T}, (r, arg1, args...))
Reactive(r::T) where T = convert(Reactive{T}, r)

Base.convert(::Type{T}, x::T) where {T<:Reactive} = x  # resolves ambiguity with convert(::Type{T}, x::T) in base/essentials.jl
Base.convert(::Type{T}, x) where {T<:Reactive} = T(x)

Base.convert(::Type{Reactive}, (r, m)::Tuple{T,Int}) where T = m < 16 ? Reactive{T}(Observable(r), m, PUBLIC) : Reactive{T}(Observable(r), PUBLIC, m)

Base.convert(::Type{Reactive{T}}, (r, m)::Tuple{T, Int}) where T = m < 16 ? Reactive{T}(Observable(r), m, PUBLIC) : Reactive{T}(Observable(r), PUBLIC, m)
Base.convert(::Type{Reactive{T}}, (r, w)::Tuple{T, Bool}) where T = Reactive{T}(Observable(r), PUBLIC, w, false, "")
Base.convert(::Type{Reactive{T}}, (r, m, nw)::Tuple{T, Int, Bool}) where T = Reactive{T}(Observable(r), m, nw, false, "")
Base.convert(::Type{Reactive{T}}, (r, nbw, nfw)::Tuple{T, Bool, Bool}) where T = Reactive{T}(Observable(r), PUBLIC, nbw, nfw, "")
Base.convert(::Type{Reactive{T}}, (r, m, nbw, nfw)::Tuple{T, Int, Bool, Bool}) where T = Reactive{T}(Observable(r), m, nbw, nfw, "")
Base.convert(::Type{Reactive{T}}, (r, m, nbw, nfw, s)::Tuple{T, Int, Bool, Bool, String}) where T = Reactive{T}(Observable(r), m, nbw, nfw, s)
Base.convert(::Type{Reactive{T}}, (r, m, u)::Tuple{T, Int, Int}) where T = Reactive{T}(Observable(r), m, u)
Base.convert(::Type{Observable{T}}, r::Reactive{T}) where T = getfield(r, :o)

Base.getindex(r::Reactive{T}) where T = _maybe_lock(getfield(r, :lock)) do
  Base.getindex(getfield(r, :o))
end
Base.setindex!(r::Reactive{T}) where T = _maybe_lock(getfield(r, :lock)) do
  Base.setindex!(getfield(r, :o))
end
function Base.setindex!(r::Reactive{T}, val) where T
  # Mirrors Observables.jl's own setindex!/notify logic, but the lock is only
  # held for the value-write + listener-snapshot step — never across the
  # listener calls themselves, which can be arbitrarily slow (a WS send that
  # blocks on Observables.jl's own delivery confirmation, another
  # synchronize!-driven cascade, etc). Holding the lock across that would
  # stall every other thread touching this same Reactive for the full
  # duration of every listener's work — including, for a `synchronize!`-linked
  # hub, every other session's own cascaded update.
  o = getfield(r, :o)
  snapshot = _maybe_lock(getfield(r, :lock)) do
    invalid = if hasfield(typeof(o), :isinvalid)
      o.isinvalid !== nothing && o.isinvalid(o.val, val)
    else
      hasfield(typeof(o), :ignore_equal_values) && o.ignore_equal_values && isequal(o.val, val)
    end
    if invalid
      nothing
    else
      o.val = val
      (o.val, copy(Observables.listeners(o)), update_revision!(r))
    end
  end
  snapshot === nothing && return false
  stored_value, ls, revision = snapshot
  notify_listeners(stored_value, ls, nothing, revision)
end

# pass indexing and property methods to referenced variable
function Base.getindex(r::Reactive{T}, arg1, args...) where T
  _maybe_lock(getfield(r, :lock)) do
    getindex(getfield(r, :o).val, arg1, args...)
  end
end

function Base.setindex!(r::Reactive{T}, val, arg1, args...) where T
  stored_value, callbacks, revision = _maybe_lock(getfield(r, :lock)) do
    setindex!(getfield(r, :o).val, val, arg1, args...)
    (r[], copy(Observables.listeners(r)), update_revision!(r))
  end
  notify_listeners(stored_value, callbacks, nothing, revision)
end

Base.setindex!(r::Reactive, val, ::typeof(!)) = _maybe_lock(getfield(r, :lock)) do
  getfield(r, :o).val = val
  update_revision!(r)
  val
end
Base.getindex(r::Reactive, ::typeof(!)) = _maybe_lock(getfield(r, :lock)) do
  getfield(r, :o).val
end

function Base.getproperty(r::Reactive{T}, field::Symbol) where T
  if field in (:o, :r_mode, :no_backend_watcher, :no_frontend_watcher, :lock) # fieldnames(Reactive)
    getfield(r, field)
  else
    # forward property :val to respective field of Observable
    if field == :val
      _maybe_lock(getfield(r, :lock)) do
        getfield(r, :o).val
      end
    else
      _maybe_lock(getfield(r, :lock)) do
        getproperty(getfield(r, :o).val, field)
      end
    end
  end
end

function Base.setproperty!(r::Reactive{T}, field::Symbol, val) where T
  if field in fieldnames(Reactive)
    setfield!(r, field, val)
  else
    # forward property :val to respective field of Observable
    if field == :val
      _maybe_lock(getfield(r, :lock)) do
        getfield(r, :o).val = val
        update_revision!(r)
        val
      end
    else
      stored_value, callbacks, revision = _maybe_lock(getfield(r, :lock)) do
        setproperty!(getfield(r, :o).val, field, val)
        (r[], copy(Observables.listeners(r)), update_revision!(r))
      end
      notify_listeners(stored_value, callbacks, nothing, revision)
    end
  end
end

function Base.hash(r::T) where {T<:Reactive}
  hash((( getfield(r, f) for f in fieldnames(typeof(r)) if f !== :lock ) |> collect |> Tuple))
end

function Base.:(==)(a::T, b::R) where {T<:Reactive,R<:Reactive}
  hash(a) == hash(b)
end

Observables.observe(r::Reactive{T}, args...; kwargs...) where T = Observables.observe(getfield(r, :o), args...; kwargs...)
Observables.listeners(r::Reactive{T}, args...; kwargs...) where T = Observables.listeners(getfield(r, :o), args...; kwargs...)

# Reactive-specific overrides of on/off/notify, so ANY caller — Stipple's own
# watchers/debounce/throttle, synchronize!, or arbitrary user code — gets the
# lock automatically via normal dispatch, with no changes needed at the call
# site. Delegates onto the wrapped raw Observable, which is what actually
# owns the unlocked `.val`/`.listeners` that Observables.jl mutates.
function Observables.on(f, r::Reactive; weak::Bool = false, priority::Int = 0, update::Bool = false)
  # `on(...; update=true)` calls `f` immediately with the current value —
  # replicated here (rather than delegating wholesale to the raw Observable's
  # `on`) so that immediate call happens AFTER releasing the lock, not nested
  # inside it: `f` can itself be a synchronize!-installed closure that writes
  # to and locks a DIFFERENT Reactive, and holding this one's lock across that
  # is exactly the cross-lock nesting that risks a deadlock.
  o = getfield(r, :o)
  val, revision = _maybe_lock(getfield(r, :lock)) do
    Observables.register_callback(o, priority, f)
    (update ? o[] : nothing, update && f isa SyncListener ? update_revision!(r) : nothing)
  end
  for g in Observables.addhandler_callbacks
    g(f, r)
  end
  if update
    revision === nothing ? f(val) : f(val, revision)
  end
  return Observables.ObserverFunction(f, r, weak)
end

Observables.off(r::Reactive, obsfunc::Observables.ObserverFunction) = Observables.off(r, obsfunc.f)
function remove_observer!(observable::AbstractObservable, f)
  state = observable isa Reactive ? getfield(observable, :lock) : nothing
  _maybe_lock(state) do
    callbacks = Observables.listeners(observable)
    index = findfirst(callback -> last(callback) === f, callbacks)
    index === nothing && return false
    deleteat!(callbacks, index)
    true
  end
end

function Observables.off(r::Reactive, f)
  removed = if f isa SyncListener
    lock(SYNC_REGISTRATION_LOCK) do
      remove_observer!(r, f)
    end
  else
    remove_observer!(r, f)
  end
  if removed
    for callback in Observables.removehandler_callbacks
      callback(r, f)
    end
  end
  removed
end

function notify_listeners(val, listeners, priority = nothing, revision = nothing)
  for (p, f) in listeners
    priority === nothing || (priority isa Int ? p == priority : priority(p)) || continue
    result = revision !== nothing && f isa SyncListener ? Base.invokelatest(f, val, revision) : Base.invokelatest(f, val)
    result isa Consume && result.x && return true
  end
  false
end

function Base.notify(r::Reactive)
  # Same rationale as setindex! above: snapshot value + listeners under the
  # lock, then invoke listeners after releasing it, so a slow/cascading
  # listener never blocks other threads from touching this Reactive.
  o = getfield(r, :o)
  val, ls, revision = _maybe_lock(getfield(r, :lock)) do
    (o[], copy(Observables.listeners(o)), update_revision!(r))
  end
  notify_listeners(val, ls, nothing, revision)
end

function Base.notify(r::Reactive, priority::Union{Int, Function, Nothing})
  o = getfield(r, :o)
  val, ls, revision = _maybe_lock(getfield(r, :lock)) do
    (o[], copy(Observables.listeners(o)), update_revision!(r))
  end
  notify_listeners(val, ls, priority, revision)
end

@static if isdefined(Observables, :appendinputs!)
    Observables.appendinputs!(r::Reactive{T}, obsfuncs) where T = Observables.appendinputs!(getfield(r, :o), obsfuncs)
end

import Base.map!
@inline Base.map!(f::F, r::Reactive, os...; update::Bool=true) where F = Base.map!(f::F, getfield(r, :o), os...; update=update)

Base.axes(r::Reactive, args...) = Base.axes(getfield(getfield(r, :o), :val), args...)
Base.lastindex(r::Reactive, args...) = Base.lastindex(getfield(getfield(r, :o), :val), args...)

const R = Reactive
const PUBLIC = 1
const PRIVATE = 2
const READONLY = 4
const JSFUNCTION = 8
const NO_BACKEND_WATCHER = 16
const NO_FRONTEND_WATCHER = 32
const NO_WATCHER = 48
const NON_REACTIVE = 64
const LOCKABLE = 128

"""
    _reactive_flag(flag::QuoteNode) -> Symbol

Translates a `:flagname` passed to `@in`/`@out`/etc. (e.g. `@in :lockable x = 10`)
into the symbol of the corresponding mode constant, for splicing into the same
`updatemode`-tuple slot that `no_backend_watcher`/`no_frontend_watcher`/
`non_reactive` already use. Errors on an unrecognized flag rather than silently
ignoring a typo.
"""
function _reactive_flag(flag::QuoteNode)
  flag.value === :lockable && return :LOCKABLE
  flag.value === :non_reactive && return :NON_REACTIVE
  error("Unknown Reactive flag :$(flag.value). Supported: :lockable, :non_reactive")
end

"""
    type ReactiveModel

The abstract type that is inherited by Stipple models. Stipple models are used for automatic 2-way data sync and data
exchange between the Julia backend and the JavaScript/Vue.js frontend.

### Example

```julia
Base.@kwdef mutable struct HelloPie <: ReactiveModel
  plot_options::R{PlotOptions} = PlotOptions(chart_type=:pie, chart_width=380, chart_animations_enabled=true,
                                            stroke_show = false, labels=["Slice A", "Slice B"])
  piechart::R{Vector{Int}} = [44, 55]
  values::R{String} = join(piechart, ",")
end
```
"""
abstract type ReactiveModel end

Base.getindex(model::ReactiveModel, fieldname::Symbol) = getfield(model, fieldname)

function Base.setindex!(model::ReactiveModel, value, fieldname::Symbol)
    field = getfield(model, fieldname)
    if field isa Reactive
      field.val = value  # locked "silent set" (Base.setproperty!(::Reactive, :val, ...)) — no notify
    else
      field = value
    end
end
function Base.setindex!(model::ReactiveModel, value, field::Symbol, priorities)
    setindex!(model, value, field)
    model[field] isa Reactive && notify(model[field], priorities)
    value
end

function Base.setproperty!(model::ReactiveModel, fieldname::Symbol, value)
    field = getfield(model, fieldname)
    if field isa Reactive
        field[] = value
    else
        setfield!(model, fieldname, value)
    end
end

struct MixinExpr
  M::Union{Expr, Symbol, QuoteNode}
  prefix::String
  postfix::String
end

export @vars, @define_mixin, @clear_cache, clear_cache, @clear_route, clear_route, @mixin
export synchronize!, unsynchronize!, enable_locking!

export getchannel

function getchannel(m::M) where {M<:ReactiveModel}
  getfield(m, :channel__)
end


function setchannel(m::M, value) where {M<:ReactiveModel}
  setfield!(m, :channel__, String(value))
end

const AUTOFIELDS = [:isready, :isprocessing, :fileuploads, :ws_disconnected, :isconnected] # not DRY but we need a reference to the auto-set fields
const INTERNALFIELDS = [:channel__, :modes__, :handlers__, :observerfunctions__] # not DRY but we need a reference to the auto-set fields

@pour reactors begin
  channel__::Stipple.ChannelName = Stipple.channelfactory()
  handlers__::Vector{Function} = Function[]
  observerfunctions__::Vector{ObserverFunction} = ObserverFunction[]
  modes__::LittleDict{Symbol, Int} = LittleDict(INTERNALFIELDS .=> PRIVATE)
  isready::Stipple.R{Bool} = false
  isprocessing::Stipple.R{Bool} = false
  channel_::String = "" # not sure what this does if it's empty
  fileuploads::Stipple.R{Dict{AbstractString,AbstractString}} = Dict{AbstractString,AbstractString}()
  ws_disconnected::Stipple.R{Bool} = false
end

function split_expr(expr)
  expr.args[1] isa Symbol ? (expr.args[1], nothing, expr.args[2]) : (expr.args[1].args[1], expr.args[1].args[2], expr.args[2])
end

function expr_isa_var(ex)
  ex isa Symbol && return true
  while ex isa Expr
    if ex.head == :call && ex.args[1] in (:getfield, :getproperty) || ex.head == :.
      ex = ex.args[2]
    else
      return false
    end
  end

  return ex isa QuoteNode && ex.value isa Symbol
end

function var_to_storage(T, prefix = "", postfix = ""; mode = READONLY, mixin_name = nothing)
  M, m = if T isa DataType
    # typeof(t) instead of T is necessary to also cover cases, where a constructor of an abstract type is defined
    # this is the case for abstract ReactiveModel types, but maybe the case for
    # mixins defined in extensions, e.g. PBPlotWithEvents from StipplePlotlyPlotlyBaseExt
    t = T()
    typeof(t), t
  else
    typeof(T), T
  end

  fields = collect(fieldnames(M))
  values = Any[getfield.(RefValue(m), fields)...]
  ftypes = Any[fieldtypes(M)...]
  has_reactives = any(ftypes .<: Reactive)

  # if m has no reactive fields, we assume that all fields should be made reactive, default mode is READONLY
  if !has_reactives
    for (i, (f, type, v)) in enumerate(zip(fields, ftypes, values))
      f in [INTERNALFIELDS..., AUTOFIELDS...] && continue
      rtype = Reactive{type}
      ftypes[i] = rtype
      values[i] = !isa(T, DataType) && expr_isa_var(mixin_name) ? Expr(:call, rtype, Expr(:., mixin_name, QuoteNode(f)), mode) : rtype(v, mode)
    end
  end
  storage = LittleDict{Symbol, Expr}()
  for (f, type, v) in zip(fields, ftypes, values)
    f = f in [INTERNALFIELDS..., AUTOFIELDS...] ? f : Symbol(prefix, f, postfix)
    v isa Symbol && (v = QuoteNode(v))
    storage[f] = v isa QuoteNode || v isa Expr ? :($f::$type = $v) : :($f::$type = Stipple._deepcopy($v))
  end
  # fix channel field, which is not reconstructed properly by the code above
  storage[:channel__] = :(channel__::String = Stipple.channelfactory())

  storage
end

function merge_storage(storage_1::AbstractDict, storage_2::AbstractDict;
  keep_channel = true, context::Module, handlers_expr::Union{Vector, Nothing} = nothing)

  m1 = haskey(storage_1, :modes__) ? Core.eval(context, storage_1[:modes__].args[end]) : LittleDict{Symbol, Int}()
  m2 = haskey(storage_2, :modes__) ? Core.eval(context, storage_2[:modes__].args[end]) : LittleDict{Symbol, Int}()
  modes = merge(m1, m2)

  keep_channel && haskey(storage_2, :channel__) && (storage_2 = delete!(copy(storage_2), :channel__))
  for (field, expr) in storage_2
    field == :modes__ && continue

    reactive = startswith(string(Stipple.split_expr(expr)[2]), r"(Stipple\.)?R(eactive)?($|{)")
    if reactive
      deletemode!(modes, field)
    else
      setmode!(modes, get(m2, field, PUBLIC), field)
    end
  end
  
  # merge handlers
  if haskey(storage_1, :handlers__) && haskey(storage_2, :handlers__)
    for storage in (storage_1, storage_2)
      haskey(storage, :handlers__) && postwalk!(storage[:handlers__]) do ex
        MacroTools.@capture(ex, Stipple._deepcopy(x_)) ? x : ex
      end
    end
    h1 = find_assignment(storage_1[:handlers__]).args[end]
    h2 = find_assignment(storage_2[:handlers__]).args[end]

    h1 isa Expr && (h1 = h1.args)
    h2 isa Expr && (h2 = h2.args[2:end])

    # if prefix or postfix is set, we need to create a new handler function
    # the name of the function is composed of the name of the target model
    # the mixin model with prefix and postfix and the suffix "_handlers"
    if handlers_expr !== nothing
      prefix, postfix = handlers_expr[1:2]
      handlers_expr = handlers_expr[3:end]
      h1_name = string(get(h1, 2, ""))
      endswith(h1_name, "_handlers") && (h1_name = h1_name[1:end-9])
      h2_name = string(get(h2, 1, ""))
      endswith(h2_name, "_handlers") && (h2_name = h2_name[1:end-9])
      handlers_fn_name = Symbol(h1_name, "_", prefix, h2_name, postfix, "_handlers")
      function_expr = :(function $handlers_fn_name(__model__)
        $(handlers_expr...)  
        __model__
      end)
      @eval context $function_expr
      h2 = [handlers_fn_name]
    end
    append!(h1, h2)
    delete!(storage_2, :handlers__)
  end
  storage = merge(storage_1, storage_2)
  storage[:modes__] = :(modes__::Stipple.LittleDict{Symbol, Int} = $modes)

  storage
end

function find_assignment(expr)
  assignment = nothing

  if isa(expr, Expr) && !contains(string(expr.head), "=")
    for arg in expr.args
      assignment = if isa(arg, Expr)
        find_assignment(arg)
      end
    end
  elseif isa(expr, Expr) && contains(string(expr.head), "=")
    assignment = expr
  else
    assignment = nothing
  end

  assignment
end

function get_varname(expr)
  expr = find_assignment(expr)
  var = expr.args[1]
  var isa Symbol ? var : var.args[1]
end

function assignment_to_conversion(expr)
  expr = copy(expr)
  expr.head = :call
  pushfirst!(expr.args, :convert)
  expr.args[2] = expr.args[2].args[2]
  expr
end

function let_eval!(expr, let_block, m::Module, is_non_reactive::Bool = true)
  Rtype = isnothing(m) || ! isdefined(m, :R) ? :(Stipple.R) : :R
  with_type = expr.args[1] isa Expr && expr.args[1].head == :(::)
  var = with_type ? expr.args[1].args[1] : expr.args[1]
  let_expr = Expr(:let, let_block, Expr(:block, with_type ? assignment_to_conversion(expr) : expr.args[end]))
  val = try
    @eval m $let_expr
  catch ex
    with_type || @info "Could not infer type of $var, setting it to `Any`, consider adding a type annotation"
    :__Any__
  end

  T = val === :__Any__ ? Any : typeof(val)
  val_qn = QuoteNode(val)
  val === :__Any__ || push!(let_block.args, is_non_reactive ? :(var = $val_qn) : :($var = $Rtype{$T}($val_qn)))
  return val, T
end

# deterimine the variables that need to be evaluated to infer the type of the variable
function required_evals!(expr, vars::Set, all_vars::Set)
  expr isa LineNumberNode && return vars
  expr = find_assignment(expr)
  # @mixin statements are currently not evaluated
  expr === nothing && return vars
  if expr.args[1] isa Symbol
    x = expr.args[1]
    push!(vars, x)
    push!(all_vars, x)
  elseif expr.args[1] isa Expr && expr.args[1].head == :(::)
    x = expr.args[1].args[1]
    push!(all_vars, x)
  end
  MacroTools.postwalk(expr.args[end]) do ex
    MacroTools.@capture(ex, x_[]) && x ∈ all_vars && push!(vars, x)
    ex
  end
  return vars
end

function parse_expression!(expr::Expr, @nospecialize(mode) = nothing, source = nothing, m::Union{Module, Nothing} = nothing, let_block::Union{Expr, Nothing} = nothing, vars::Set = Set(); lockable::Bool = false)
  expr = find_assignment(expr)

  Rtype = isnothing(m) || ! isdefined(m, :R) ? :(Stipple.R) : :R

  (isa(expr, Expr) && contains(string(expr.head), "=")) ||
  error("Invalid binding expression -- use it with variables assignment ex `@in a = 2`")

  # args[end] instead of args[2] because of potential LineNumberNode
  var = expr.args[1]
  varname = var isa Expr ? var.args[1] : var

  is_non_reactive = mode === nothing
  mode === nothing && (mode = PRIVATE)
  context = isnothing(m) ? @__MODULE__() : m

  # evaluate the expression in the context of the module and append the corresponding assignment to the let_block
  # bt only if var is in the set of required 'vars'
  val = 0
  T = DataType
  let_block !== nothing && varname ∈ vars && ((val, T) = let_eval!(expr, let_block, m, is_non_reactive))

  mode = mode isa Symbol && ! isdefined(context, mode) ? :(Stipple.$mode) : mode
  type = if isa(var, Expr) && var.head == Symbol("::")
    # change type T to type R{T} if the variable is reactive
    is_non_reactive || (var.args[end] = :($Rtype{$(var.args[end])}))
  else # no type is defined, so determine it from the type of the default value
    try
      # add type definition `::R{T}` to the var where T is the type of the default value
      T = let_block === nothing ? typeof(@eval(context, $(expr.args[end]))) : T
      expr.args[1] = is_non_reactive ? :($var::$T) : :($var::$Rtype{$T})
      is_non_reactive ? T : Rtype
    catch ex
      # if the default value is not defined, we can't infer the type
      # so we just set the type to R{Any}
      @info "Could not infer type of $var, setting it to R{Any}"
      expr.args[1] = is_non_reactive : :($var::Any) : :($var::$Rtype{Any})
      is_non_reactive ? :($var::Any) : :($Rtype{Any})
    end
  end

  # no_backend_watcher/no_frontend_watcher are never set true via this macro
  # path, so the third constructor argument only ever needs to carry LOCKABLE
  # -- follows the same context-qualification as `mode` above, in case
  # LOCKABLE isn't directly accessible (e.g. not `using`-imported) in `m`.
  updatemode = lockable ? (isdefined(context, :LOCKABLE) ? :LOCKABLE : :(Stipple.LOCKABLE)) : 0
  is_non_reactive || (expr.args[end] = :($type($(expr.args[end]), $mode, $updatemode)))
  varname, expr
end

parse_expression(expr::Expr, mode = nothing, source = nothing, m = nothing, let_block::Union{Expr, Nothing} = nothing, vars::Set = Set()) = parse_expression!(copy(expr), mode, source, m, let_block, vars)

function parse_mixin_params(params)
  striplines!(params)
  mixin, prefix, postfix = if length(params) == 1 && params[1] isa Expr && hasproperty(params[1], :head) && params[1].head == :(::)
    params[1].args[2], string(params[1].args[1]), ""
  elseif length(params) == 1
    params[1], "", ""
  elseif length(params) == 2
    params[1], string(params[2]), ""
  elseif length(params) == 3
    params[1], string(params[2]), string(params[3])
  else
    error("1, 2, or 3 arguments expected, found $(length(params))")
  end
  mixin, prefix, postfix
end

macro mixin(expr...)
  MixinExpr(parse_mixin_params(collect(expr))...)
end

function add_brackets!(expr, varnames)
  expr isa Expr || return expr
  ex = Stipple.find_assignment(expr)
  ex === nothing && return expr
  val = ex.args[end]
  if val isa Symbol && val ∈ varnames
    ex.args[end] = :($val[])
    return expr
  elseif val isa Expr
    postwalk!(val) do x
      if x isa Symbol && x ∈ varnames
        :($x[])
      else
        x
      end
    end
  end
  expr
end

macro var_storage(expr, handler = nothing)
  m = __module__
  expr = macroexpand(m, expr) |> MacroTools.flatten
  if !isa(expr, Expr) || expr.head != :block
    expr = quote $expr end
  end

  storage = init_storage(handler)

  source = nothing
  required_vars = Set()
  all_vars = Set()
  let_block = Expr(:block, :(_ = 0))
  required_evals!.(expr.args, RefValue(required_vars), RefValue(all_vars))
  add_brackets!.(expr.args, RefValue(required_vars))
  mixins = Mixin[]
  for e in expr.args
    if e isa LineNumberNode
      source = e
      continue
    end
    mode = :PUBLIC
    reactive = true
    lockable = false
    if e isa Expr && e.head == :(=)
      #check whether flags are set
      if e.args[end] isa Expr && e.args[end].head == :tuple
        flags = e.args[end].args[2:end]
        if length(flags) > 0 && flags[1] ∈ [:PUBLIC, :READONLY, :PRIVATE, :JSFUNCTION, :NON_REACTIVE]
          newmode = intersect(setdiff(flags, [:NON_REACTIVE]), [:READONLY, :PRIVATE, :JSFUNCTION])
          length(newmode) > 0 && (mode = newmode[end])
          reactive = :NON_REACTIVE ∉ flags
          lockable = :LOCKABLE ∈ flags
          e.args[end] = e.args[end].args[1]
        end
      end
      var, ex = parse_expression!(e, reactive ? mode : nothing, source, m, let_block, required_vars; lockable)
      # prevent overwriting of control fields
      var ∈ [INTERNALFIELDS..., AUTOFIELDS...] && continue
      if reactive == false
          Stipple.setmode!(storage[:modes__], getfield(Stipple, mode), var)
      end

      storage[var] = ex
    else
      if e isa MixinExpr
        M_expr, prefix, postfix = e.M, e.prefix, e.postfix
        M = @eval(m, $M_expr)
        push!(mixins, Mixin(M, prefix, postfix))
        mixin_storage = Stipple.var_to_storage(M, prefix, postfix; mixin_name = M_expr)

        pre_length = lastindex(prefix)
        post_length = lastindex(postfix)
    
        handlers_expr_name = Symbol(M_expr, :var"!_handlers_expr")
        handlers_expr = if pre_length + post_length > 0 && isdefined(m, handlers_expr_name)
          varnames = setdiff(collect(keys(mixin_storage)), Stipple.AUTOFIELDS, Stipple.INTERNALFIELDS)
          oldvarnames = [Symbol("$var"[1 + pre_length:end-post_length]) for var in varnames]
          # make a deepcopy of the handlers_expr, because we modify it by prefix and postfix
          handlers_expr = deepcopy(@eval(m, $handlers_expr_name))
          for h in handlers_expr
            h isa Expr || continue
            postwalk!(h) do x
              if x isa Symbol && x ∈ oldvarnames
                Symbol(prefix, x, postfix)
              elseif x isa QuoteNode && x.value isa Symbol && x.value ∈ oldvarnames
                QuoteNode(Symbol(prefix, x.value, postfix))
              else
                x
              end
            end
          end
          vcat([prefix, postfix], handlers_expr)
        else
          nothing
        end
        merge!(storage, merge_storage(storage, mixin_storage; context = m, handlers_expr))
      end
      :modes__, e
    end
  end

  storage[:mixins__] = Expr(:ref, Stipple.Mixin, mixins...)
  esc(:($storage))
end

Stipple.Genie.Router.delete!(M::Type{<:ReactiveModel}) = Stipple.Genie.Router.delete!(Symbol(Stipple.routename(M)))

"""
    clear_route(App)

Unregisters `App`'s page route, so it gets freshly re-registered the next time the app
is served.
"""
function clear_route(M::Type{<:ReactiveModel})
  Stipple.Genie.Router.delete!(M)
  return nothing
end

"""
    @clear_route App

Unregisters `App`'s page route. See [`clear_route`](@ref).
"""
macro clear_route(App)
  :(Stipple.clear_route($(esc(App))))
end

"""
    clear_cache(App)

Clears `App`'s dependencies and route together (see [`clear_deps!`](@ref) and
[`clear_route`](@ref)), e.g. to force a full refresh after changing how `App` is set up.
"""
function clear_cache(M::Type{<:ReactiveModel})
  Stipple.clear_deps!(M)
  clear_route(M)
  return nothing
end

"""
    @clear_cache App

Clears `App`'s dependencies and route. See [`clear_cache`](@ref).
"""
macro clear_cache(App)
  :(Stipple.clear_cache($(esc(App))))
end

function clear_cache_subtypes(M::Type{<:ReactiveModel})
  for AM in filter(k -> k isa DataType && k <: M, keys(Stipple.DEPS))
    clear_cache(AM)
  end
  return nothing
end

function restore_constructor(::Type{T}) where T<:ReactiveModel
  # When Revise registeres macros it seems to execute them and to delete most of the traces, e.g. it
  # deletes constructors of structs it created. As we define a variable that points to the latest compiled struct
  # the program throws an error when it tries to access the deleted constructor.
  # This function redefines the deleted constructor by referring to the constructor of the latest valid version.
  parent = parentmodule(T)
  AM = get_abstract_type(T)
  abstract_modelname = AM.name.name
  modelconst = Symbol(abstract_modelname, '!')

  M = getfield(parent, modelconst)
  length(methods(M, ())) > 0 && return false

  nn = split(String(M.name.name), '_')
  i = tryparse(Int, nn[end])
  i === nothing && return T
  undef_modelname = Symbol(modelconst, '_', i)
  i -= 1

  while i > 0
      modelname = Symbol(modelconst, '_', i)
      M = getfield(parent, modelname)
      if length(methods(M, ())) > 0
        # latest true definition found, so redefine the constructor
        ex = :(begin
          Stipple.REVISE_DEBUG_INFO[] && @info "Redefining model constructor"
          $undef_modelname(; kwargs...) = $modelname(; kwargs...)
        end)
        @eval parent $ex
        return true
      end
      i -= 1
  end
  return false
end

macro type(modelname, storage)
  M = if modelname isa DataType
    # this was necessary for nested macros or mixins, not sure whether this is still the case
    # in this snippet, it is required: `@app MyApp @in x = 1; :(Stipple.@type $MyApp LittleDict()) |> eval`
    parent = parentmodule(modelname)
    modelname = modelname.name.name
    parent
  else
    __module__
  end

  modelconst = Symbol(modelname, '!')

  output = quote end
  storage = @eval __module__ $storage

  mixins = if haskey(storage, :mixins__)
    __module__.eval(pop!(storage, :mixins__))
  else
    Mixin[]
  end
  output.args = collect(values(storage))

  ex = quote
    abstract type $modelname <: Stipple.ReactiveModel end

    Stipple.@kwredef mutable struct $modelconst <: $modelname
      $output
    end

    function $modelname(; kwargs...)
      # Check existence of constructor, it might have been removed by Revise.
      # In that case reset the modelconst to the latest valid version
      # via the get_concrete_type method, see below
      if @isdefined($modelconst) && length(methods($modelconst, ())) == 0
        Stipple.restore_constructor($modelconst)
      end
      $modelconst(; kwargs...)
    end

    function Stipple.get_concrete_type(::Type{$modelname})
      if @isdefined($modelconst) && length(methods($modelconst, ())) == 0
        Stipple.restore_constructor($modelconst)
      end
      $modelconst
    end

    delete!.(Base.RefValue(Stipple.DEPS), filter(x -> x isa Type && x <: $modelname, keys(Stipple.DEPS)))
    Stipple.Genie.Router.delete!(Symbol(Stipple.routename($modelname)))

    $modelname
  end
  
  if isempty(mixins)
    if isdefined(M, modelname)
      insert!(ex.args, 3, :(Base.delete_method.(methods(Stipple.mixins, (Type{<:$modelname},), $M))))
    end
  else
    insert!(ex.args, 3, :(Stipple.mixins(::Type{<:$modelname}) = $mixins))
  end

  # propagate the source location to the @app macro, so that the correct file and line number is shown in error messages
  i1 = findfirst(expr -> (expr isa Expr && findfirst(e -> e isa Expr && (e.head == :struct), expr.args) !== nothing), ex.args)
  i2 = findfirst(e -> e isa Expr && (e.head == :struct), ex.args[i1].args)
  ex.args[i1].args[i2].args[3].args[1] isa LineNumberNode && (ex.args[i1].args[i2].args[3].args[1] = __source__)
  
  ex |> esc
end

"""
`@vars(expr)`
```
@vars MyDashboard begin
  a::Int = 1
  b::Float64 = 2
  c::String = "Hello"
  d::String = "readonly", NON_REACTIVE, READONLY
  e::String = "private",  NON_REACTIVE, PRIVATE
end
```
"""
macro vars(modelname, expr)
  quote
    Stipple.@type($modelname, Stipple.@var_storage($expr))
  end |> esc
end

macro define_mixin(mixin_name, expr)
  storage = @eval(__module__, Stipple.@var_storage($expr))
  delete!.(RefValue(storage),  [:channel__, Stipple.AUTOFIELDS...])
  mixins = pop!(storage, :mixins__)

  quote
      Base.@kwdef struct $mixin_name
          $(values(storage)...)
      end
  end |> esc
end

#===#

mutable struct Settings
  readonly_pattern
  private_pattern
end
Settings(; readonly_pattern = r"_$", private_pattern = r"__$") = Settings(readonly_pattern, private_pattern)

function Base.hash(r::T) where {T<:ReactiveModel}
  hash((( getfield(r, f) for f in fieldnames(typeof(r)) ) |> collect |> Tuple))
end

function Base.:(==)(a::T, b::R) where {T<:ReactiveModel,R<:ReactiveModel}
  hash(a) == hash(b)
end

#===#

struct MissingPropertyException{T<:ReactiveModel} <: Exception
  property::Symbol
  entity::T
end
Base.string(ex::MissingPropertyException) = "Entity $entity does not have required property $property"

#===#

"""
    const JS_DEBOUNCE_TIME

Debounce time used to indicate the minimum duration that an input must pause before a front-end change is sent to the backend (for example to batch send
payloads when the user types into an text field, to avoid overloading the server).
"""
const JS_DEBOUNCE_TIME = 300 #ms
"""
    const JS_THROTTLE_TIME

Throttle time used to indicate the minimum duration before a new input signal is sent to the backend (for example to update a model variable with a
lower frequency, to avoid overloading the server).
"""
const JS_THROTTLE_TIME = 0   #ms
const SETTINGS = Settings()


"""
    Base.notify(@nospecialize(observable::AbstractObservable), priority::Union{Int, Function})

Implement observable notification with priority filtering.

### Example
```
# only notify listeners with priority 1
notify(observable, 1)

# only notify listeners with priority greater than 0
notify(observable, >(0))

# notify all listeners except those with priority 1
notify(observable, ≠(1))
```
"""
function Base.notify(@nospecialize(observable::AbstractObservable), priority::Union{Int, Function, Nothing})
  val = observable[]
  for (p, f) in Observables.listeners(observable)::Vector{Pair{Int, Any}}
      priority === nothing || (priority isa Int ? p == priority : priority(p)) || continue
      result = Base.invokelatest(f, val)
      if result isa Consume && result.x
          # stop calling callbacks if event got consumed
          return true
      end
  end
  return false
end

"""
Locked snapshot of `o`'s listeners, so callers can safely iterate it without
racing a concurrent `on`/`off` mutating the live vector underneath them. Only
Reactive has a lock to take; a plain Observable is returned best-effort
unlocked (see the `synchronize!`/`unsynchronize!` docs on using a `Reactive`
hub for thread-safety).
"""
_snapshot_listeners(o::Reactive) = _maybe_lock(getfield(o, :lock)) do
  copy(Observables.listeners(o))
end
_snapshot_listeners(o::AbstractObservable) = copy(Observables.listeners(o))

struct SyncListener{O<:AbstractObservable} <: Function
  target::O
  priority::Int
end

const SYNC_REGISTRATION_LOCK = ReentrantLock()

function Observables.off(observable::Observable, listener::SyncListener)
  removed = lock(SYNC_REGISTRATION_LOCK) do
    remove_observer!(observable, listener)
  end
  if removed
    for callback in Observables.removehandler_callbacks
      callback(observable, listener)
    end
  end
  removed
end

function register_sync_listener(listener::SyncListener, source::AbstractObservable, priority::Int; update = false)
  if source isa Reactive
    observable = getfield(source, :o)
    value, revision = _maybe_lock(getfield(source, :lock)) do
      Observables.register_callback(observable, priority, listener)
      (update ? observable[] : nothing, update ? update_revision!(source) : nothing)
    end
  else
    Observables.register_callback(source, priority, listener)
    value, revision = update ? source[] : nothing, nothing
  end
  Observables.ObserverFunction(listener, source, false), value, revision
end

function (listener::SyncListener)(value)
  listener.target.val = value
  notify(listener.target, !=(listener.priority))
end

function (listener::SyncListener)(value, revision::UInt64)
  target = listener.target
  if !(target isa Reactive) || getfield(target, :lock) === nothing
    return listener(value)
  end

  state = getfield(target, :lock)
  snapshot = _maybe_lock(state) do
    revision <= state.revision && return nothing
    observable = getfield(target, :o)
    observable.val = value
    state.revision = revision
    (observable.val, copy(Observables.listeners(observable)))
  end
  snapshot === nothing && return false
  stored_value, callbacks = snapshot
  notify_listeners(stored_value, callbacks, !=(listener.priority), revision)
end

function get_synced_observers(o::AbstractObservable)
  oo = AbstractObservable[]
  for cb in getindex.(_snapshot_listeners(o), 2)
      cb isa SyncListener || continue
      push!(oo, cb.target)
  end
  unique!(oo)
end

function get_syncing_listeners(o::AbstractObservable)
  cbs = Function[]
  for cb in getindex.(_snapshot_listeners(o), 2)
      cb isa SyncListener || continue
      push!(cbs, cb)
  end
  return cbs
end

function loop_check(o1::AbstractObservable, o2::AbstractObservable)
  loop_warn = true
  pool = get_synced_observers(o2)
  while o1 ∉ pool
    loop_warn = false
    new_pool = AbstractObservable[]
    for o in pool
      o_pool = get_synced_observers(o)
      setdiff!(o_pool, pool, new_pool)
      if !isempty(o_pool)
        (loop_warn = o1 ∈ o_pool) && break
        union!(new_pool, o_pool)
      end
    end
    (loop_warn || isempty(new_pool)) && break
    union!(pool, new_pool)
  end
  
  return loop_warn
end

"""
    synchronize!(o1::AbstractObservable, o2::AbstractObservable; priority::Union{Int,Nothing} = nothing, update = true, biderectional = false)

Synchronize two observables by setting the value of `o1` to the value of `o2`.
Other than `connect!()` this function works bidirectional without creating a loop back.
Synchronizing multiple observables is possible, but care should be taken to always synchronize to the same root observable.

### parameters
- `o1::AbstractObservable`: The first observable to synchronize.
- `o2::AbstractObservable`: The observable to synchronize with
- `priority::Union{Int,Nothing}`: The priority of the synchronization listeners.

    The priority is used as identifier of a synchronization pair.
    If more than one observables is synchronized they should have different priorities.
    If `nothing` (default), search for a unique priority so that the order of synchronization is identical to 
    the order of synchronize!() calls.
- `update::Bool`: If `true` then `o1` will be updated with the value of `o2`, default: `true`
- `biderectional`: If `true` (default) perform two-way synchronization, if `false` sync o1 to follow o2.
    The latter functionally identical to `connect!()`, however `unsynchronize!()` only works correctly on 
    variables synced with `synchronize!()`
  
### Example 1

```
o = Observable(0)
on(o -> println("o: \$o"), o)

o1 = Observable(1)
on(o1 -> println("o1: \$o1"), o)

o2 = Observable(2)
on(o2 -> println("o2: \$o2"), o)

synchronize!(o1, o)
synchronize!(o2, o)

o[] = 10;
# o: 10
# o1: 10
# o2: 10

o1[] = 11;
# o: 11
# o1: 11
# o2: 11

o2[] = 12;
# o: 12
# o1: 12
# o2: 12
```

### Example 2
```
using Stipple, Stipple.ReactiveTools
using StippleUI

const X = Observable(0)

@app Observer begin
    @in x = 0

    @onchange isready begin
        synchronize!(__model__.x, X)
    end
end

@event Observer :finalize begin
    println("unsynchronizing ...")
    @info unsynchronize!(__model__.x)
    notify(__model__, Val(:finalize))
end

@page("/", slider(1:100, :x), model = Observer)

@debounce Observer x 0
@throttle Observer x 10

up()
```

### Example 3

Modification of Example 2 to sync only tabs with the same session id (i.e. the same browser).

```
using Stipple, Stipple.ReactiveTools
using StippleUI
using GenieSession

const XX = Dict{String, Reactive}()

@app Observer begin
    @in x = 0
    @private session = ""

    @onchange isready begin
        r = get!(XX, session, R(x))
        synchronize!(__model__.x, r)
    end
end

@page("/", slider(1:100, :x), model = Observer, post = model -> begin model.session[] = session().id; nothing end)

@event Observer :finalize begin
    println("unsynchronizing ...")
    @info unsynchronize!(__model__.x)
    notify(__model__, Val(:finalize))
end

@debounce Observer x 0
@throttle Observer x 10

up()
```
Note that `post` has been used to attach the session id to the model. Make sure that the
attached function returns nothing in order to proceed with the page rendering.
If `post` returns a value, the page will render that value instead of the page content.
For further information see [`@page`](@ref).

Unsynchronization via the event :finalize is important to suppress syncing to models
that have been replaced by page reloading or navigation.

### Thread-safety

A plain `Observable` (as used for `X`/`XX` above) has no locking of its own and is not
protected against concurrent access from multiple sessions under
`server_ws_handler_mode = :threads` — use a `Reactive` for any hub that will be
`synchronize!`-linked from more than one session. Enable locking on every shared
`Reactive` with `enable_locking!` before it is accessible to concurrent tasks,
or declare model fields with `@in :lockable`. When all synchronized participants
are lock-enabled `Reactive`s, delayed updates cannot overwrite newer values.
Intermediate updates may be skipped. A handler returning `Consume(true)` can
still stop propagation. Plain `Observable`s and Reactives without locking do
not provide this ordering guarantee.
"""
function synchronize!(o1::AbstractObservable, o2::AbstractObservable; priority::Union{Int,Nothing} = nothing, update = true, bidirectional = true)
  registration = lock(SYNC_REGISTRATION_LOCK) do
    if priority === nothing
      priorities = getindex.(_snapshot_listeners(o2), 1)
      union!(priorities, getindex.(_snapshot_listeners(o1), 1))
      setdiff!(priorities, typemin(Int))
      priority = isempty(priorities) ? -1 : minimum(priorities) - 1
    end

    loop_check(o1, o2) && return nothing
    first_listener = SyncListener(o1, priority)
    first_handle, value, revision = register_sync_listener(first_listener, o2, priority; update)
    handles = ObserverFunction[first_handle]
    if bidirectional
      second_handle, _, _ = register_sync_listener(SyncListener(o2, priority), o1, priority)
      push!(handles, second_handle)
    end
    handles, value, revision
  end

  if registration === nothing
    @warn "Synchronization loop detected, skipping synchronization"  
    return ObserverFunction[]
  end

  handles, value, revision = registration
  for handle in handles, callback in Observables.addhandler_callbacks
    callback(handle.f, handle.observable)
  end
  if update
    revision === nothing ? handles[1].f(value) : handles[1].f(value, revision)
  end
  handles
end


"""
    unsynchronize!(o::AbstractObservable, o_sync::Union{AbstractObservable, Nothing} = nothing)

Remove synchronization of observables.

### Parameters
- `o::AbstractObservable`: The observable to unsynchronize.
- `o_sync::Union{AbstractObservable, Nothing}`: The observable to unsynchronize with,
  if `nothing` (default) remove all bidirectional synchronizations and all unidirectional synchronizations from `o`,
  if `o_sync` is passed, remove all synchronizations between `o` and `o_sync`.
  
### Example 1

```
o = Observable(0)
on(o -> println("o: \$o"), o)
o1 = Observable(1)
on(o1 -> println("o1: \$o1"), o)
o2 = Observable(2)
on(o2 -> println("o2: \$o2"), o)
o3 = Observable(3)

synchronize!(o1, o)
synchronize!(o2, o)
synchronize!(o3, o, biderectional = false)

# unsync o2 only
unsynchronize!(o2)

# wrong way of unsyncing o3, because it's unidirectional
unsynchronize!(o3)

# correct way of unsyncing o3
unsynchronize!(o3, o)

# unsync all syncs from o
unsynchronize!(o)
```
"""
function unsynchronize!(o::AbstractObservable, o_sync::Union{AbstractObservable, Nothing} = nothing)
  oo1 = o_sync === nothing ? (o,) : (o, o_sync)
  oo2 = o_sync === nothing ? (nothing,) : (o_sync, o)
  # two runs to cover all unidirectional syncs if two observables are passed
  # single run if o2 === nothing, readonyly syncs from other observables are not removed
  # however, unidirectional syncs to other observables are removed
  removed = Tuple{AbstractObservable, Function}[]
  lock(SYNC_REGISTRATION_LOCK) do
    for (o1, o2) in zip(oo1, oo2)
      cbs1 = get_syncing_listeners(o1)
      for cb in cbs1
        o_source = cb.target
        o2 === nothing || o_source === o2 || continue
        # remove back syncs if o2 === nothing
        if o2 === nothing
          cbs2 = filter!(cb -> cb.target === o1, get_syncing_listeners(o_source))
          for back in cbs2
            remove_observer!(o_source, back) && push!(removed, (o_source, back))
          end
        end
        remove_observer!(o1, cb) && push!(removed, (o1, cb))
      end
    end
  end
  for (source, listener) in removed, callback in Observables.removehandler_callbacks
    callback(source, listener)
  end
  nothing
end

const DEBUG_MODELS = OrderedDict{String, ReactiveModel}()
const DEBUG_MODELS_MAX_LENGTH = Ref(10)
const DEBUG_MODELS_TIMEOUT = RefValue{Period}(Second(60))
const DEBUG_MODELS_ENABLED = RefValue{Union{Nothing, Bool}}(nothing)

"""
    store_debug_model(model::ReactiveModel)

Store a ReactiveModel instance for debugging if the parameter :debug_id is set and 
remove it from storage after a timeout defined by DEBUG_MODELS_TIMEOUT. The timeout can be modified by 
adding a parameter :debug_timeout, which defines the timeout in Seconds. Floating point values are allowed.
If a model has been stored it can be retrieved by using `debug_model(id::String; timeout)`.
"""
function store_debug_model(model::ReactiveModel)
  if DEBUG_MODELS_ENABLED[] === nothing && Genie.isprod() || DEBUG_MODELS_ENABLED[] === false
    return nothing
  end
  debug_id = params(:debug_id, nothing)
  debug_id === nothing && return
  delete!(DEBUG_MODELS, debug_id)
  DEBUG_MODELS[debug_id] = model
  length(DEBUG_MODELS) > DEBUG_MODELS_MAX_LENGTH[] && popfirst!(DEBUG_MODELS)
  
  # use Float64 as timeout to guarantee compatibility with Julia 1.6
  timeout = tryparse(Float64, params(:debug_timeout, ""))
  timeout === nothing && (timeout = Dates.toms(DEBUG_MODELS_TIMEOUT[]) / 1000)
  timeout > 0 && Timer(timeout) do _
    stored_model = pop!(DEBUG_MODELS, debug_id, nothing)
    # if the model we removed had been replaced, put it back
    stored_model !== nothing && stored_model !== model && push!(DEBUG_MODELS, debug_id => stored_model)
  end
  return nothing
end

"""
    debug_model(id::String)

Retrieve the model corresponding to the debug id 'id'. If timeout > 0 is specified wait for a model to be stored.
In order to store a model, call the desired page with a query parameter 'debug_id' and optionally specify a timeout (in s)
after which the model will be deleted from the storage to prevent misuse and to allow for garbage collection.

### Example
url = URI("http://localhost:8000/?debug_id=window_1&debug_timeout=10")
using Electron
win = Window(url, options => Dict("sandbox" => true))
model = Stipple.debug_model("window_1"; timeout = 10)
# start testing/debugging
"""
function debug_model(id::String; timeout::Union{Real, Period} = Second(0))
  timeout isa Real && (timeout = Millisecond(round(1000 * timeout)))
  model = get(DEBUG_MODELS, id, nothing)
  t0 = Dates.now()
  while model === nothing && now() - timeout < t0
    sleep(0.2)
    model = get(DEBUG_MODELS, id, nothing)
  end
  return model
end