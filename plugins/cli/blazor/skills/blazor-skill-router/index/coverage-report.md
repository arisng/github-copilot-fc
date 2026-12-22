# Blazor skill coverage report

Generated 2026-12-04 13:56 UTC.

**55 skills indexed** · **9 applicable aspects** · **8 covered** · **1 gaps**

| Aspect | Applicable | Status | Covered by | Signals (sample) |
|---|---|---|---|---|
| Hosting model & render modes | yes | covered | blazor-render-modes, create-blazor-project, coordinate-components, support-prerendering, convert-blazor-server-to-webapp | tests/Blazor.Tests/Analyzers/RenderModePlacementAnalyzerTests.cs [InteractiveAuto], tests/Blazor.Tests/Analyzers/RenderModePlacementAnalyzerTests.cs [ExcludeFromInteractiveRouting], tests/Blazor.Tests/Architecture/AppWiringTests.cs [AddInteractiveServerComponents] |
| UI components & styling | yes | covered | blazor-component-layout, blazor-blueprint-ui, plan-ui-change, author-component, use-igniteui-blazor, coordinate-components, support-prerendering, convert-blazor-server-to-webapp | Taskfile.yml [tailwind], tests/Blazor.Tests/Architecture/AppWiringTests.cs [BlazorBlueprint], tests/Blazor.Tests/Architecture/PageConventionTests.cs [BlazorBlueprint] |
| Blazor Blueprint (repo-specific) | yes | covered | blazor-blueprint-ui | tests/Blazor.Tests/Architecture/AppWiringTests.cs [BlazorBlueprint], tests/Blazor.Tests/Architecture/PageConventionTests.cs [BlazorBlueprint], src/Blazor/App.razor [BlazorBlueprint] |
| Forms & validation | yes | covered | collect-user-input, fetch-and-send-data | src/Blazor.Client/Features/Landing/Index.razor [EditForm], src/Blazor.Client/Features/Landing/Index.razor [DataAnnotations], src/Blazor.Client/Features/Landing/Index.razor [ValidationMessage] |
| State management & MVVM | yes | covered | coordinate-components | tests/Blazor.Tests/Architecture/RouteDiscoveryTests.cs [CascadingValue], src/Blazor/App.razor [CascadingParameter], src/Blazor.Client/Routes.razor [CascadingValue] |
| JS interop | yes | covered | use-js-interop | tests/Blazor.Tests/Architecture/PageConventionTests.cs [IJSRuntime], src/Blazor.Client/Layout/RenderModeBadge.razor [invokeAsync] |
| Data access & APIs | no | n/a | dotnet-webapi, create-datadriven-aspnetcore, fetch-and-send-data | — |
| Auth & security | no | n/a | configure-auth, use-igniteui-blazor | — |
| Real-time (SignalR) | yes | covered | convert-blazor-server-to-webapp | src/Blazor.Client/Layout/RenderModeBadge.razor [SignalR] |
| AgentBlazor — AI agent chat integration | no | n/a | ab-agent-audit, ab-agent-builder, ab-agent-registration, ab-capability-authoring, ab-chat-composer, ab-chat-session-browser, ab-chat-session-management, ab-cli, ab-context-assembly, ab-contribution, ab-conversation-store, ab-demo-feature-overseer, ab-entity-design, ab-in-chat-features, ab-inspector, ab-licensing, ab-middleware-authoring, ab-mud-components, ab-multitenancy, ab-prompt-engineering, ab-provider-config, ab-release, ab-remote-chat, ab-skill-selector, ab-testing, ab-tool-authoring, ab-uat-spec, ab-ui-integration, roadmap-triage | — |
| Testing | yes | covered | csharp-expert | Taskfile.yml [.Tests.csproj], tests/Blazor.Tests/Blazor.Tests.csproj [xunit], tests/Blazor.Tests/Blazor.Tests.csproj [Xunit] |
| Performance | no | n/a | blazor-wasm-aot | — |
| Aspire & cloud | no | n/a | aspire, aspire-deployment, aspire-init, aspire-monitoring, aspire-orchestration, aspireify, add-aspire-to-blazor, fetch-and-send-data | — |
| Deployment & DevOps | yes | GAP | — | Taskfile.yml [PublishContainer], Taskfile.yml [ContainerRepository], Taskfile.yml [deploy-local] |

## Gaps — skills to implement or install

- **Deployment & DevOps** (`deployment-devops`): Implement a repo-level skill under `.github/skills/` for project conventions, or install a user-level skill for general deployment & devops technique.

## Not applicable (aspect not detected in this repo)

Data access & APIs, Auth & security, AgentBlazor — AI agent chat integration, Performance, Aspire & cloud
