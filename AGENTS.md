# AGENTS.md

shinygenui lets a language model build a Shiny interface from a
designated catalog of components. Read `DESIGN.md` first. It is the main
architecture document and must be updated whenever the architecture
changes.

## Workflow

- Before calling a milestone or PR complete, run `devtools::document()`
  and `devtools::check()`. The result must have **0 errors, 0 warnings,
  0 notes**. R is available locally, so do not assume that the checks
  pass.
- Dependency sources in `deps-src/` are provided for reference and must
  not be edited. Regenerate them with `okr sync`; see
  `deps-src/_manifest.md` for versions. If you are unsure how ellmer,
  shinychat, or Shiny behaves, read the version in `deps-src/` instead
  of guessing.
- testthat suites under `tests/testthat/` must never touch the network,
  an LLM, or a real browser. Test Shiny behavior with
  [`shiny::testServer`](https://rdrr.io/pkg/shiny/man/testServer.html)
  and
  [`genui_call()`](https://nanx.me/shinygenui/reference/genui_call.md)
  objects created by hand.
- Live LLM acceptance tests live in `tests/manual/`. Never run them
  automatically; see the README in that directory. The `.env` file at
  the package root contains `OPENAI_API_KEY`, `SHINYGENUI_MODEL`, and
  `SHINYGENUI_EFFORT`. Git and R builds ignore this file. Load it with
  `readRenviron(".env")`, never commit or print it, and do not add model
  or reasoning effort fallbacks to the live tests.
- `tests/manual/scripted-test-browser.R` checks how the chat displays
  tool calls and text from the model, and that `markdown_card` sanitizes
  its text on the canvas. A script replaces the model, so it needs
  Chrome but no LLM or key. testthat does not run it. Run it whenever
  shinychat or ellmer changes, and when you change how tool results are
  displayed or how a component renders text from the model.

## Architecture invariants (do not break)

- The model never emits code, and the package never calls
  [`eval()`](https://rdrr.io/r/base/eval.html) or
  [`parse()`](https://rdrr.io/r/base/parse.html) on model output. Tool
  arguments are plain data. The pure
  [`genui_dispatch()`](https://nanx.me/shinygenui/reference/genui_dispatch.md)
  function validates them before anything is rendered and does not
  depend on Shiny or an LLM.
- Every tool is registered with `convert = FALSE`, so
  [`genui_dispatch()`](https://nanx.me/shinygenui/reference/genui_dispatch.md)
  receives the model’s arguments as parsed from JSON. It is the only
  place that validates them and the only place that decides their R
  form. Do not rely on the provider to enforce the tool schema: only
  strict mode providers such as `chat_openai()` do.
- Every call to `insertUI()` or `removeUI()` supplies `session =`
  explicitly. Component servers run under
  `shiny::withReactiveDomain(session, ...)`. Tools run inside ellmer’s
  asynchronous promise chains, where the current reactive domain is not
  reliable.
- Instance ids (`c1`, `c2`, …) are assigned deterministically and never
  reused. Trace entries are plain lists that can be encoded as JSON.
  Values from Shiny inputs are deliberately not recorded, so replay
  restores their defaults.
- `update_component` creates the module again inside the same shell,
  which preserves its position and ids. The registry stores observer
  handles and destroys them when a component is updated or removed.
  Shiny output render functions cannot be unregistered. An update
  replaces them, while a removal leaves them suspended.
- Errors while handling tools must propagate as R conditions and must
  never crash the session. ellmer turns each condition into a tool error
  using [`conditionMessage()`](https://rdrr.io/r/base/conditions.html),
  so the message is shown to the model. Make it useful: name the invalid
  value and list the valid choices.
- Text supplied by the model reaches the chat only as plain text.
  shinychat sanitizes the model’s own messages, but it renders the
  `title`, `html`, and `markdown` of a tool result as trusted HTML.
  Build every result with `tool_display()`, which passes the body as
  `text`. Titles hold only fixed wording and component names, and they
  name the operation, not one instance, because shinychat shows a group
  of calls under one title. The instance id is the `label`.
- A component never turns an argument into trusted HTML. Arguments are
  text from the model, so do not pass one to
  [`htmltools::HTML()`](https://rstudio.github.io/htmltools/reference/HTML.html)
  or [`shiny::markdown()`](https://rdrr.io/pkg/shiny/man/markdown.html).
  `markdown_card` passes its text as a plain string to
  [`shinychat::output_markdown_stream()`](https://posit-dev.github.io/shinychat/r/reference/output_markdown_stream.html),
  which sanitizes it in the browser.
- One ellmer `Chat` per Shiny session. Component `description`s and
  `inst/prompts/system.md` are part of the product. Edit them with care.

## Gotchas learned in this codebase

- In cli, a message that interpolates two vectors makes `{?s}` fail with
  “Multiple quantities for pluralization”. Prefix the message with
  `{cli::qty(length(x))}`. Wrappers around `cli_abort()` must pass
  `.envir = parent.frame()` and a `call` argument, or interpolation
  happens in the wrong frame.
- Never let text supplied by the model reach the cli or glue
  interpolator. It may contain braces or JSON. Format it with
  [`sprintf()`](https://rdrr.io/r/base/sprintf.html) first, then
  interpolate the result as a single value.
- [`R6::R6Class`](https://r6.r-lib.org/reference/R6Class.html) requires
  names to be unique across `public`, `private`, and `active`.
- whisker treats `""` as truthy; pass `NULL` to suppress a template
  section.
- ellmer types are S7: class vectors look like
  `c("ellmer::TypeEnum", "ellmer::Type", "S7_object")`. Read properties
  with `attr(x, "values", exact = TRUE)` and related calls.
  [`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html)
  requires the function’s formals to exactly match the declared
  `arguments`. Generate formals with
  [`rlang::new_function()`](https://rlang.r-lib.org/reference/new_function.html)
  and
  [`rlang::pairlist2()`](https://rlang.r-lib.org/reference/pairlist2.html).
- ellmer’s default `convert = TRUE` reshapes tool arguments before the
  tool function runs: an array of enums becomes a factor, an array of
  objects a tibble, and a missing required scalar `NA`. Calling a tool
  function directly in a test skips that step, which once hid a bug. The
  tools now set `convert = FALSE`. To mimic a real call in a test, use
  `do.call(tool, json_args('{...}'))` from `tests/testthat/helper.R`,
  which passes arrays as unnamed lists and `null` as `NULL`.
- `chat_openai(api_key = )` is deprecated; use
  `credentials = function() list(api_key = ...)` in tests.
- [`shiny::MockShinySession`](https://rdrr.io/pkg/shiny/man/MockShinySession.html)
  implements `sendInsertUI`/`sendRemoveUI` as functions that warn and do
  nothing. Full engine paths still run under `testServer`; wrap calls in
  [`suppressWarnings()`](https://rdrr.io/r/base/warning.html).
- shinychat DOM (0.5.x): messages render in `div.shiny-chat-messages`
  inside `<shiny-chat-container id="...">` (class selector, not
  element); user input arrives as `input$<id>_user_input`, cancel as
  `input$<id>_cancel`. Each tool activity row is a
  `button.shiny-chat-tool-group__row`. Inside an expanded group, each
  call is a `button.shiny-chat-tool-call-row__summary`. A result’s body
  is only in the DOM once its row is expanded.
- Progressive rendering timing: components land on the canvas while the
  model is still streaming narration. Any assertion that chat is “quiet”
  must first wait for the stream in progress to finish. Since shinychat
  0.5.1 the browser reveals streamed text at a typing pace, so a message
  keeps growing for a moment after the server has sent all of it.
- Much of shinychat’s behavior is in its JavaScript bundle, which the
  testthat suite cannot see: what is sanitized, and how tool rows are
  titled. `tests/manual/scripted-app/` shows how to observe it without
  an LLM. It replaces `stream_async` on a real `Chat` with a
  [`coro::async_generator()`](https://coro.r-lib.org/reference/async_generator.html)
  that yields `ContentToolRequest` objects and the results of the real
  tools. To compare two shinychat releases, install one into a temporary
  library and put that library first in
  [`.libPaths()`](https://rdrr.io/r/base/libPaths.html).
- `$` on a list matches names partially. A clear plan has `ids` but no
  `id`, so `plan$id` returns its `ids`. Use `plan[["id"]]` for a field
  that may be absent.
- shinytest2 refuses to run without `NOT_CRAN=true` (scripts may
  `Sys.setenv` it themselves).
- The scripts in `tests/manual/` run at the top level of `Rscript`,
  where [`on.exit()`](https://rdrr.io/r/base/on.exit.html) never fires.
  They do not need it for cleanup: when a script stops on an error, such
  as a timeout in `wait_for_js()`, R exits and takes the Shiny process
  and Chrome with it.
