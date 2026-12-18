@testitem "Indexing with `end`" setup=[StippleTestSetup] begin
    using DataFrames
    r = R([1, 2, 3])
    on(r) do r
        r[end - 1] += 1
    end
    @test r[end] == 3
    r[end] = 4
    @test r[end - 1] == 3
    @test r[end] == 4

    df = DataFrame(:a => 1:3, :b => 12:14)
    @test df[end, 1] == 3
    @test df[end, end] == 14
    @test df[:, end] == 12:14
end

@testitem "Reactive callbacks receive converted values" setup=[StippleTestSetup] begin
    reactive = R(1.0)
    received = Ref{Any}()
    on(value -> (received[] = value), reactive)

    reactive[] = 2
    @test received[] === 2.0
end

@testitem "Reactive listener locking" setup=[StippleTestSetup] begin
    reactive = R([0])
    @test enable_locking!(reactive) === reactive
    reactive_lock = getfield(reactive, :lock).lock
    @test enable_locking!(reactive) === reactive
    @test getfield(reactive, :lock).lock === reactive_lock
    callback_locked = Ref(false)
    handle = on(reactive) do value
        callback_locked[] = islocked(reactive_lock)
    end

    reactive[1] = 2
    @test !callback_locked[]
    @test handle.observable === reactive

    lock(reactive_lock)
    removal = @async off(handle)
    yield()
    @test !istaskdone(removal)
    unlock(reactive_lock)
    wait(removal)
    @test isempty(Stipple.Observables.listeners(reactive))

    weak_handle = on(identity, reactive; weak = true)
    finalize(weak_handle)
    @test isempty(Stipple.Observables.listeners(reactive))

    reactive = R(Ref(0))
    enable_locking!(reactive)
    reactive_lock = getfield(reactive, :lock).lock
    on(reactive) do value
        callback_locked[] = islocked(reactive_lock)
    end
    reactive.x = 3
    @test reactive.x == 3
    @test !callback_locked[]
end

@testitem "Silent reactive updates respect locking" setup=[StippleTestSetup] begin
    reactive = enable_locking!(R(1))
    reactive_lock = getfield(reactive, :lock).lock
    lock(reactive_lock)
    update = @async Stipple.setindex_withoutwatchers!(reactive, 2)
    yield()
    @test reactive[] == 1
    unlock(reactive_lock)
    wait(update)
    @test reactive[] == 2
end

@testitem "Bulk listener removal respects locking" setup=[StippleTestSetup] begin
    reactive = enable_locking!(R(0))
    on(identity, reactive)
    reactive_lock = getfield(reactive, :lock).lock
    lock(reactive_lock)
    removal = @async Stipple.off!(reactive)
    yield()
    @test !istaskdone(removal)
    @test length(Stipple.Observables.listeners(reactive)) == 1
    unlock(reactive_lock)
    wait(removal)
    @test isempty(Stipple.Observables.listeners(reactive))

    on(identity, reactive)
    removed = Ref(false)
    hook = function (source, listener)
        if source === reactive
            removed[] = !islocked(reactive_lock) && !islocked(Stipple.SYNC_REGISTRATION_LOCK)
        end
    end
    push!(Stipple.Observables.removehandler_callbacks, hook)
    try
        @test Stipple.off!(reactive, [1]) == BitVector([true])
        @test removed[]
    finally
        filter!(callback -> callback !== hook, Stipple.Observables.removehandler_callbacks)
    end
end

@testitem "Latest synchronized value wins" setup=[StippleTestSetup] begin
    hub = enable_locking!(R(0))
    mirror = enable_locking!(R(0))
    started = Channel{Nothing}(1)
    release = Channel{Nothing}(1)

    on(hub; priority = 1) do value
        if value == 1
            put!(started, nothing)
            take!(release)
        end
    end
    synchronize!(mirror, hub; update = false)

    older = @async hub[] = 1
    take!(started)
    hub[] = 2
    put!(release, nothing)
    wait(older)

    @test hub[] == 2
    @test mirror[] == 2

    on(mirror; priority = 1) do value
        if value == 3
            put!(started, nothing)
            take!(release)
        end
    end
    older = @async mirror[] = 3
    take!(started)
    hub[] = 4
    put!(release, nothing)
    wait(older)

    @test hub[] == 4
    @test mirror[] == 4

    peer = enable_locking!(R(0))
    synchronize!(peer, mirror; update = false)
    on(mirror; priority = 1) do value
        if value == 5
            put!(started, nothing)
            take!(release)
        end
    end
    older = @async hub[] = 5
    take!(started)
    hub[] = 6
    put!(release, nothing)
    wait(older)

    @test hub[] == 6
    @test mirror[] == 6
    @test peer[] == 6
end

@testitem "Concurrent synchronization registration" setup=[StippleTestSetup] begin
    hub = enable_locking!(R(0))
    mirrors = [enable_locking!(R(0)) for index in 1:24]
    ready = Channel{Nothing}(length(mirrors))
    start = Channel{Nothing}(length(mirrors))
    tasks = map(mirrors) do mirror
        Threads.@spawn begin
            put!(ready, nothing)
            take!(start)
            synchronize!(mirror, hub; update = false)
        end
    end
    for mirror in mirrors
        take!(ready)
        put!(start, nothing)
    end
    fetch.(tasks)
    priorities = first.(Stipple.Observables.listeners(hub))
    @test length(unique(priorities)) == length(mirrors)
    hub[] = 1
    @test all(mirror -> mirror[] == 1, mirrors)
end

@testitem "Concurrent synchronized updates converge" setup=[StippleTestSetup] begin
    hub = enable_locking!(R(0))
    mirrors = [enable_locking!(R(0)) for index in 1:8]
    for mirror in mirrors
        synchronize!(mirror, hub; update = false)
    end

    @sync for index in eachindex(mirrors)
        Threads.@spawn begin
            for value in 1:200
                mirrors[index][] = 200 * (index - 1) + value
            end
        end
    end

    @test all(mirror -> mirror[] == hub[], mirrors)
end

@testitem "Synchronization initialization callbacks" setup=[StippleTestSetup] begin
    hub = enable_locking!(R(2))
    mirror = enable_locking!(R(0))
    callback_locked = Ref(true)
    on(mirror) do value
        callback_locked[] = islocked(Stipple.SYNC_REGISTRATION_LOCK)
    end

    handles = synchronize!(mirror, hub)
    @test mirror[] == 2
    @test !callback_locked[]
    off.(handles)
end

@testitem "Synchronization respects consumed updates" setup=[StippleTestSetup] begin
    hub = enable_locking!(R(0))
    mirror = enable_locking!(R(0))
    on(hub; priority = 1) do value
        value == 7 ? Consume(true) : nothing
    end
    synchronize!(mirror, hub; update = false)

    hub[] = 7
    @test hub[] == 7
    @test mirror[] == 0
    hub[] = 8
    @test mirror[] == 8
end

@testitem "Concurrent synchronization initialization" setup=[StippleTestSetup] begin
    hub = enable_locking!(R(1))
    mirror = enable_locking!(R(0))
    started = Channel{Nothing}(1)
    release = Channel{Nothing}(1)
    callback_locked = Ref(true)
    hook = function (listener, source)
        if source === hub && listener isa Stipple.SyncListener
            callback_locked[] = islocked(Stipple.SYNC_REGISTRATION_LOCK)
            put!(started, nothing)
            take!(release)
        end
    end

    push!(Stipple.Observables.addhandler_callbacks, hook)
    try
        registration = @async synchronize!(mirror, hub)
        take!(started)
        hub[] = 2
        put!(release, nothing)
        fetch(registration)
        @test !callback_locked[]
        @test hub[] == 2
        @test mirror[] == 2
    finally
        filter!(callback -> callback !== hook, Stipple.Observables.addhandler_callbacks)
    end
end

@testitem "Synchronization" setup=[StippleTestSetup] begin
    # synchronize! is defined for AbstractObservables, so works for both Observables and Reactives
    o = Observable(0)
    o1 = Observable(1)
    o2 = Observable(2)
    o3 = Observable(3)
    r1 = Reactive(4)

    synchronize!(o1, o, update = false)
    synchronize!(o2, o, update = false)
    synchronize!(o3, o, update = false)
    synchronize!(r1, o, update = false)

    @test o1[] == 1
    @test o2[] == 2
    @test o3[] == 3
    @test r1[] == 4

    o[] = 10
    @test o1[] == 10
    @test o2[] == 10
    @test o3[] == 10
    @test r1[] == 10

    o1[] = 20
    @test o[] == 20
    @test o2[] == 20
    @test o3[] == 20
    @test r1[] == 20

    o2[] = 30
    @test o[] == 30
    @test o1[] == 30
    @test o3[] == 30
    @test r1[] == 30

    r1[] = 40
    @test o[] == 40
    @test o1[] == 40
    @test o2[] == 40
    @test o3[] == 40

    @test_logs (:warn, "Synchronization loop detected, skipping synchronization") synchronize!(o1, o)
    @test_logs (:warn, "Synchronization loop detected, skipping synchronization") synchronize!(o, o3)

    unsynchronize!(o1)
    o1[] = 50
    @test o[] == 40
    @test o2[] == 40
    @test o3[] == 40
    @test r1[] == 40

    o[] = 60
    @test o1[] == 50

    unsynchronize!(o)
    o[] = 70
    @test o1[] == 50
    @test o2[] == 60
    @test o3[] == 60

    o = Observable(0)
    o1 = Observable(1)
    synchronize!(o1, o; bidirectional = false)

    @test length(o.listeners) == 1
    @test length(o1.listeners) == 0

    unsynchronize!(o1)
    @test length(o.listeners) == 1

    unsynchronize!(o1, o)
    @test length(o.listeners) == 0

    source = Observable(0)
    target = Observable(0)
    other = Observable(0)
    unrelated = let o1 = other, priority = 10
        value -> (o1[] = value + priority)
    end
    on(unrelated, source)
    synchronize!(target, source; update = false)
    unsynchronize!(source, target)
    source[] = 7
    @test target[] == 0
    @test other[] == 17

    handles = synchronize!(target, source; priority = 11)
    @test target[] == 7
    source[] = 8
    @test target[] == 8
    @test other[] == 18
    off.(handles)
    source[] = 9
    @test target[] == 8
    @test other[] == 19
end


@testitem "Headless init" setup=[StippleTestSetup] begin
    @eval begin
        @app HeadlessApp begin
            @in hx = 1
            @out hy = 0

            @onchange hx begin
                hy = 2 * hx
            end
        end
    end

    # observers that Stipple.setup attaches to every field to send changes to the clients have priority 1, @onchange handlers 0
    count_priority(m, p) = sum(count(l -> first(l) == p, getfield(m, f).o.listeners) for f in fieldnames(typeof(m)) if getfield(m, f) isa Reactive)

    normal = @eval @init(HeadlessApp)
    @test haskey(Stipple.LAST_ACTIVITY, Symbol(getchannel(normal)))
    @test count_priority(normal, 1) > 0

    headless = @eval @init(HeadlessApp, headless = true)
    @test headless isa typeof(normal)
    # no purge timer registration and no sending of changes ...
    @test !haskey(Stipple.LAST_ACTIVITY, Symbol(getchannel(headless)))
    @test count_priority(headless, 1) == 0
    # ... but the handlers of the model are attached and work
    @test count_priority(normal, 0) > 0
    @test count_priority(headless, 0) == count_priority(normal, 0)
    headless.hx[] = 21
    @test headless.hy[] == 42
    # the channel marks the model as having no clients, and push! returns without trying to send
    @test getchannel(headless) == Stipple.HEADLESS_CHANNEL
    @test getchannel(normal) != Stipple.HEADLESS_CHANNEL
    @test push!(headless, :hx => headless.hx) === false

    # a model without a browser has no client to wait for: it is ready, and not ready only if asked for
    @test headless.isready[]
    @test !normal.isready[]
    not_ready = @eval @init(HeadlessApp, headless = true, isready = nothing)
    @test !not_ready.isready[]
end

@testitem "isready keyword of init_model runs the handlers" setup=[StippleTestSetup] begin
    @eval begin
        @app ReadyApp begin
            @in rx = 0
            @out ry = 0

            @onchange isready begin
                isready || return
                ry = 7
            end
        end
    end

    m = @eval @init(ReadyApp)
    @test !m.isready[] && m.ry[] == 0
    m = @eval @init(ReadyApp, isready = m -> true)
    @test m.isready[] && m.ry[] == 7
    # a headless model is ready by default, and its handlers have run
    m = @eval @init(ReadyApp, headless = true)
    @test m.isready[] && m.ry[] == 7
end
