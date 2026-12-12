@testitem "Multipage Reactive API (implicit)" setup=[StippleTestSetup] begin
    @eval p1 = @page("/app1", "hello", model = App1)
    @eval p2 = @page("/app2", "world", model = App2)
    channel1a = get_channel(String(p1.route.action().body))
    channel1b = get_channel(String(p1.route.action().body))
    channel2a = get_channel(String(p2.route.action().body))
    channel2b = get_channel(String(p2.route.action().body))

    # channels have to be different
    @test channel1a != channel1b != channel2a != channel2b
end

@testitem "Multipage Reactive API (explicit)" setup=[StippleTestSetup] begin
    @eval p1 = @page("/app1", "hello", model = App1.MyApp)
    @eval p2 = @page("/app2", "world", model = App2.MyApp)
    channel1a = get_channel(String(p1.route.action().body))
    channel1b = get_channel(String(p1.route.action().body))
    channel2a = get_channel(String(p2.route.action().body))
    channel2b = get_channel(String(p2.route.action().body))

    # channels have to be different
    @test channel1a != channel1b != channel2a != channel2b
end


@testitem "Pages with models from submodules" setup=[StippleTestSetup] begin
    @eval module MultiApp
        using Stipple, Stipple.ReactiveTools

        module Index
            using Stipple, Stipple.ReactiveTools
            @app begin
                @out name = "John"
            end
        end

        module Form
            using Stipple, Stipple.ReactiveTools
            @app begin
                @in N = 0
            end
        end

        index_page = @page("/multiapp/index", "{{name}}", model = Index)
        form_page = @page("/multiapp/form", "{{N}}", model = Form)
    end

    index_type = @eval MultiApp.Index Stipple.@type
    form_type = @eval MultiApp.Form Stipple.@type
    @test MultiApp.index_page.model == index_type
    @test MultiApp.form_page.model == form_type
    @test contains(String(MultiApp.index_page.route.action().body), "window.create$(Stipple.Elements.root(index_type))(")
    @test contains(String(MultiApp.form_page.route.action().body), "window.create$(Stipple.Elements.root(form_type))(")
    # no app is created implicitly in the module calling `@page`
    @test !isdefined(MultiApp, Stipple.ReactiveTools.model_typename(MultiApp))
end
