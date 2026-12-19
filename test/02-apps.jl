@testitem "JavaScript function macro aliases" setup=[StippleTestSetup] begin
    @test macroexpand(@__MODULE__, :(@jsfn value = 1)) == macroexpand(@__MODULE__, :(@jsnfn value = 1))
    @test macroexpand(@__MODULE__, :(@jsfn :lockable value = 1)) == macroexpand(@__MODULE__, :(@jsnfn :lockable value = 1))
end

@testitem "Lockable model fields" setup=[StippleTestSetup] begin
    @eval @app LockableModelApp begin
        @in :lockable shared = 1
        @in local_value = 2
    end

    model = @eval @init(LockableModelApp, headless = true)
    @test getfield(model.shared, :lock) !== nothing
    @test getfield(model.local_value, :lock) === nothing
end

@testitem "Reactive API (explicit)" setup=[StippleTestSetup] begin
    #using .StippleTestSetup
    using Stipple.ReactiveTools
    # Disable model storage to prevent state pollution when TestApp2 is redefined later
    current_storage = Stipple.use_model_storage()
    Stipple.enable_model_storage(false)

    @app TestApp2 begin
        @in i = 100
        @out s = "Hello"

        @onchange i begin
            s = "$i"
        end
    end

    model = @init TestApp2
    model2 = @init TestApp2

    # channels have to be different
    @test model.channel__ != model2.channel__

    # check whether fields are correctly defined
    @test propertynames(model) == tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS..., :i, :s)

    # check reactivity
    model.i[] = 20
    @test model.s[] == "20"

    Stipple.enable_model_storage(current_storage)
end

@testitem "Reactive API without fields" setup=[StippleTestSetup] begin
    @eval @app EmptyApp begin end
    empty_model = @eval @init(EmptyApp, headless = true)
    @test propertynames(empty_model) == tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS...)

    @eval ready_calls = Ref(0)
    @eval @handlers EmptyApp begin
        @onchange isready begin
            ready_calls[] += 1
        end
    end
    @eval @init(EmptyApp, headless = true)
    @test (@eval ready_calls[]) == 1

    @eval @app EmptyApp begin
        @onchange isready begin
            ready_calls[] += 1
        end
    end
    @eval @init(EmptyApp, headless = true)
    @test (@eval ready_calls[]) == 2

    @eval @app RedefinedApp begin
        @in old_field = 1
    end
    @eval @app RedefinedApp begin end
    redefined_model = @eval @init(RedefinedApp, headless = true)
    @test propertynames(redefined_model) == tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS...)

    @eval @app
    implicit_model = @eval @init(headless = true)
    @test propertynames(implicit_model) == tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS...)

    @eval @app begin
        @in old_field = 1
    end
    @eval @app
    implicit_model = @eval @init(headless = true)
    @test propertynames(implicit_model) == tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS...)
end

@testitem "Reactive API with separate handlers" setup=[StippleTestSetup] begin
    @eval @app SeparateHandlersApp begin
        @in input = 2
        @in button = false
        @out output = 0
        offset = 5, NON_REACTIVE
    end

    @eval on_input(model) = (model.output[] += 1)

    @eval @handlers SeparateHandlersApp begin
        @onchange input begin
            output = 2 * input + offset
        end
        @onchange input on_input()
        @onbutton button begin
            output = input + offset
        end
        @event :update_offset begin
            offset += event[:delta]
            output = input + offset
        end
        @event SeparateHandlersApp :double_offset begin
            output = 2 * offset
        end
    end

    @eval model = @init SeparateHandlersApp
    model.input[] = 3
    @test model.output[] == 12
    model.button[] = true
    @test model.output[] == 8
    notify(model, Val(:update_offset), Dict(:delta => 2))
    @test model.offset == 7
    @test model.output[] == 10
    notify(model, Val(:double_offset), Dict())
    @test model.output[] == 14

    @eval @handlers SeparateHandlersApp begin
        @event :update_offset begin
            offset += event[:delta]
            output = 2 * offset
        end
    end
    notify(model, Val(:update_offset), Dict(:delta => 3))
    @test model.offset == 10
    @test model.output[] == 20

    @eval @app begin
        @in input = 2
        @out output = 0
        count = 1, NON_REACTIVE
    end

    @eval @handlers begin
        @onchange input begin
            output = 3 * input
        end
        @event :increment begin
            count += 1
            output = input + count
        end
    end

    @eval implicit_model = @init
    implicit_model.input[] = 4
    @test implicit_model.output[] == 12
    notify(implicit_model, Val(:increment), Dict())
    @test implicit_model.count == 2
    @test implicit_model.output[] == 6
end

@testitem "Reactive API (explicit) with mixins and handlers" setup=[StippleTestSetup] begin
    @eval @app TestApp begin
        @in i = 100
        @out s = "Hello"

        @mixin TestMixin
        @mixin mixin_::TestMixin
        @mixin TestMixin "pre_" "_post"

        @onchange i begin
            s = "$i"
        end
    end

    @eval model = TestApp |> init |> TestApp_handlers
    @test propertynames(model) ==  tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS..., :i, :s, :j, :t, :mixin_j, :mixin_t, :pre_j_post, :pre_t_post)

    # check reactivity
    @eval model.i[] = 20
    @test model.s[] == "20"

    @eval @debounce TestApp i 101
    @eval @debounce TestApp (a, b, c) 101
    @test Stipple.DEBOUNCE[TestApp][:i] == 101

    @eval @clear_debounce TestApp
    @test haskey(Stipple.DEBOUNCE, TestApp) == false
end

@testitem "Reactive API (implicit)" setup=[StippleTestSetup] begin
    @eval @app begin
        @in i2 = 100
        @out s2 = "Hello"

        @onchange i2 begin
            s2 = "$i2"
        end
    end

    @eval model = @init
    @eval model2 = @init

    # channels have to be different
    @eval @test model.channel__ != model2.channel__

    # check whether fields are correctly defined
    @eval @test propertynames(model) ==  tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS..., :i2, :s2)

    # check reactivity
    @eval model.i2[] = 20
    @test model.s2[] == "20"

    # check field-specific debouncing
    @eval @debounce i3 101
    @eval @debounce (a, b, c) 101
    @test Stipple.DEBOUNCE[Stipple.@type()][:i3] == 101

    @eval @clear_debounce
    @test haskey(Stipple.DEBOUNCE, Stipple.@type()) == false
end

@testitem "Reactive API (implicit) with mixins and handlers" setup=[StippleTestSetup] begin
    @eval @app begin
        @in i3 = 100
        @out s3 = "Hello"

        @mixin TestMixin
        @mixin mixin_::TestMixin
        @mixin TestMixin "pre_" "_post"

        @onchange i3 begin
            s3 = "$i3"
        end
    end

    @eval model = @init
    @eval @test propertynames(model) ==  tuple(Stipple.INTERNALFIELDS..., Stipple.AUTOFIELDS..., :i3, :s3, :j, :t, :mixin_j, :mixin_t, :pre_j_post, :pre_t_post)

    @eval model.i3[] = 20
    @test model.s3[] == "20"
end

@testitem "Events defined inside @app" setup=[StippleTestSetup] begin
    @eval @app begin
        @in i4 = 1
        @out s4 = ""

        @event :implicit_event begin
            s4 = "$(event["x"]) $i4"
        end
    end

    @eval model = @init
    notify(model, Val(:implicit_event), Dict("x" => 42))
    @test model.s4[] == "42 1"

    @eval @app EventApp begin
        @in i = 2
        @out s = ""
        calls = 0, NON_REACTIVE
        @mixin TestMixin

        @onchange i begin
            s = "changed"
        end

        @event :two_args begin
            calls += 1
            s = "$(event["x"]) $i $j"
        end

        @event EventApp :three_args begin
            s = "three args"
        end
    end

    model = @init EventApp
    notify(model, Val(:two_args), Dict("x" => 7))
    @test model.s[] == "7 2 101"
    @test model.calls == 1

    notify(model, Val(:three_args), Dict())
    @test model.s[] == "three args"

    model.i[] = 3
    @test model.s[] == "changed"
end

@testitem "Reactive API with mixins and handlers" setup=[StippleTestSetup] begin
    @eval @app VueCopyButton begin
        @out copied = false
    end
    
    @eval @methods VueCopyButton [
        :handleCopy => js"""function () {
            const text = typeof this.text === 'function' ? this.text() : this.text;
            Quasar.copyToClipboard(text).then(() => {
                this.copied = true;
                setTimeout(() => {
                this.copied = false;
                }, 700);
            });
        }
        """
    ]
    
    @eval @props VueCopyButton Stipple.opts(
        text = Stipple.opts(
            type = [js"String", js"Function"],
            required = true
        )
    )
    
    @eval @template VueCopyButton button(
        icon = R"this.copied ? 'check' : 'content_copy'",
        aria__label = R"this.copied ? 'Copied!' : 'Copy to clipboard'",
        flat = true, size = "sm",
        @click("this.handleCopy")
    )
    
    # defining a simple app with a copy button
    @eval @app MyApp begin
        @in text = "Copy this text"
    end

    @eval @components MyApp VueCopyButton

    component_str = json(Stipple.COMPONENTS[MyApp][:VueCopyButton])
    @test contains(component_str, repr("props"))
    @test contains(component_str, "<button icon=")
end

@testitem "Adding and removing stylesheets" setup=[StippleTestSetup] begin
    function my_css()
        [style("""
            .stipple-core .q-table tbody tr { color: inherit; }
        """)]
    end

    add_css(my_css)
    @test Stipple.Layout.THEMES[][end] == my_css

    n = length(Stipple.Layout.THEMES[])
    remove_css(my_css)
    @test length(Stipple.Layout.THEMES[]) == n - 1
    @test findfirst(==(my_css), Stipple.Layout.THEMES[]) === nothing

    add_css(my_css)
    @test Stipple.Layout.THEMES[][end] == my_css
    remove_css(my_css, byname = true)
    @test findfirst(==(my_css), Stipple.Layout.THEMES[]) === nothing
end