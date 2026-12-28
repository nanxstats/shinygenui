# shinygenui design

shinygenui lets a language model build a Shiny interface without letting
it write UI code. The app developer provides a fixed catalog of
components. When someone uses the chat, the model can create, update,
and remove instances of those components on a canvas. Components appear
as the model continues its response. The package is similar to Vercel’s
json-render and Google’s A2UI, but focuses on one language, one
framework, and the usual ways of deploying a Shiny app.

## Layers

1.  **Pure core**:
    [`genui_component()`](https://nanx.me/shinygenui/reference/genui_component.md),
    [`genui_catalog()`](https://nanx.me/shinygenui/reference/genui_catalog.md),
    and
    [`genui_dispatch()`](https://nanx.me/shinygenui/reference/genui_dispatch.md)
    define components and validate their arguments against ellmer types.
    This layer does not depend on Shiny or an LLM. Unit tests use tool
    calls created by hand.
2.  **Session state**: `GenuiRegistry` is an R6 object that stores each
    instance’s id, component name, current arguments, parent id,
    observer handles, and any reactives returned by its server. It also
    stores the id counter and the ordered trace. This layer changes R
    state but does not change the DOM.
3.  **Shiny executor**: this layer turns a plan from
    [`genui_dispatch()`](https://nanx.me/shinygenui/reference/genui_dispatch.md)
    into calls to `insertUI()` and `removeUI()`, then starts component
    modules. Every operation receives the Shiny session explicitly.
4.  **LLM support**: this layer turns the catalog into
    [`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html)
    objects, adds the tools supplied by shinygenui, builds the system
    prompt with whisker, and delegates the chat loop to
    [`shinychat::chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html).

Stateful objects, such as `GenuiRegistry`, use R6. Declarative values,
such as components, catalogs, plans, and trace entries, are plain S3
lists. Tool results use ellmer’s S7 `ContentToolResult` class. This
follows the same broad division of responsibilities used in querychat.

## Data flow

    user message → chat_server() → chat$stream_async(stream = "content") [ExtendedTask]
      → narrative text from model → chat_append() displays it
      → tool call from model (JSON arguments, parsed by ellmer but not converted)
          → compiled tool function turns the arguments into a genui_call
              → genui_dispatch(catalog, call, state)
                  checks the component, ids, argument types, and check() result
                  returns a plan for create, update, remove, or clear
              → registry applies the change and adds a trace entry
              → executor calls insertUI(..., immediate = TRUE, session = session)
                  and withReactiveDomain(session, component$server(...))
          → tool returns ContentToolResult with the id and display information
      → model receives the id and may continue with text or more tool calls

If validation, `check()`, or rendering fails, the tool function lets the
R condition propagate. ellmer catches the condition and returns its
message to the model as a tool error. The model can then correct its
request in the next turn. The error does not crash the Shiny session.

The model never writes R code, and shinygenui never calls
[`eval()`](https://rdrr.io/r/base/eval.html) or
[`parse()`](https://rdrr.io/r/base/parse.html) on model output. Tool
arguments are data that only the component functions supplied by the app
developer can interpret.

ellmer runs tools after the assistant turn that requested them is
complete, then begins another assistant turn. Each valid tool call uses
`immediate = TRUE`, so its UI can appear while `chat_append()` is still
displaying the surrounding response. This gives progressive rendering
without another transport layer.

## Instances and lifecycle

Each instance receives an id such as `c1` or `c2`. The registry owns the
counter, and it never reuses an id. The instance renders inside a shell
such as `div(id = ns("shell-c1"))`, which is appended to
`div(id = ns("canvas"))`. The component’s module id is the instance id
inside the namespace of the shinygenui module. This prevents input ids
from colliding. Once a component is present, its inputs respond through
Shiny without another request to the model.

- **Create**: dispatch assigns the next id. The executor inserts the
  shell in the canvas, or in a container when `parent_id` is supplied,
  and then runs `server(id, args, data)` in the module session.
- **Update**: `update_component(id, args)` replaces each supplied
  argument in the current arguments, then validates the result. A
  supplied value replaces the stored value as a whole, including arrays
  and objects, and `null` removes the argument. The executor destroys
  the instance’s observers, removes the contents of the shell, and
  creates its UI and server again. The shell and its position do not
  change. In version 0.1, Shiny inputs return to their defaults after an
  update because the module starts again. Preserving those values is
  future work.
- **Remove and clear**: the executor destroys observers and then removes
  the relevant shells. For a container, it removes children before their
  parent.

### Cleaning up observers

A component’s `server` function returns the result of `moduleServer()`.
The registry finds any observers in that value, including observers
nested inside lists, and calls `$destroy()` on them when the component
is updated or removed.

If the returned value has an element named `reactives`, the registry
stores it under the instance id. This is a planned hook for version 0.2.
It provides one supported channel for sharing filtered data between
components instead of a general publish and subscribe system. Nothing
reads these values in version 0.1.

Shiny cannot unregister output render functions. On update, shinygenui
uses the same ids, so the new render functions replace the old ones. On
removal, the old outputs remain suspended because there is no longer a
DOM element bound to them.

## Tools and schemas

Each catalog entry becomes an
[`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html).
shinygenui generates the function formals from the component’s argument
names because ellmer requires the formals and declared arguments to
match exactly.

An app can build its catalog inside the server function. Argument types
can therefore use values that are known in the current session. For
example, a `type_enum` can contain the column names of the current
dataset. If the model invents a column, dispatch rejects it.

shinygenui also supplies `update_component`, `remove_component`,
`clear_canvas`, and `get_canvas_state`. ellmer cannot express an update
schema that varies with the selected component, so `update_component`
accepts `args` as a string containing a JSON object. jsonlite parses
that string as data.
[`genui_dispatch()`](https://nanx.me/shinygenui/reference/genui_dispatch.md)
then validates the result against the types declared by the component,
including scalar types, array types, and enum values. These are the same
checks used for creation.

The argument name `id` is reserved. `parent_id` is also reserved and is
added automatically when a catalog contains a container.

### Argument validation

The schema sent to the provider guides the model but does not guarantee
what comes back. Some providers, such as `chat_openai()`, use OpenAI’s
strict mode, which constrains the model’s output to the schema. The
others send standard JSON Schema, which a model may not follow. Since
ellmer 0.5.1 that group includes `chat_openai_compatible()` and most
providers built on it. A model can then omit a required argument, invent
an enum value, or send the wrong type.
[`genui_dispatch()`](https://nanx.me/shinygenui/reference/genui_dispatch.md)
is therefore the only validation shinygenui relies on, and it checks
every call from every provider.

Every tool is registered with `convert = FALSE`. ellmer then calls the
tool function with the arguments as parsed from JSON: arrays are unnamed
lists, objects are named lists, and `null` is `NULL`. With ellmer’s
default `convert = TRUE`, the arguments would be reshaped for ordinary R
functions before dispatch could see them. An array of enums would become
a factor, an array of objects a data frame, and a missing required
argument `NA`. Dispatch would reject those forms or report the wrong
problem.

Dispatch validates each value and returns it in one canonical form,
which is what components, the registry, and the trace hold:

- A string, enum, boolean, integer, or number is a length-one vector.
- An array of those is an atomic vector, which may be empty.
- Any other array is an unnamed list of canonical items.
- An object is a named list of canonical fields. Fields that are `null`
  are dropped, as `null` arguments are.

Dispatch accepts the canonical form as well as the parsed JSON form, so
validating a canonical value returns it unchanged. Creation, update,
replay, and calls written by hand in R all pass through this one step.
As ellmer’s conversion does, dispatch unwraps a scalar that a model
wrapped in an array with one element.

## Trace and replay

Every successful call adds `list(op, id, component, args)` to an ordered
trace. Trace entries contain only values that can be encoded as JSON.
They do not contain environments or values from embedded Shiny inputs.
Arguments are recorded in canonical form. A trace that was written to
JSON and read back holds arrays as lists, and it replays to the same
canvas because dispatch normalizes them again.

Replay starts with a fresh registry, then passes each trace entry
through the same dispatch and execution code used for model calls.
`genui_replay(trace, catalog, target)` can therefore rebuild the canvas
without an LLM. Because replay uses the same id assignment and ids are
never reused, the rebuilt components have the same ids. Shiny inputs
return to their default values.

[`genui_trace()`](https://nanx.me/shinygenui/reference/genui_trace.md)
provides reactive access to the trace.

## Asynchronous work and Shiny sessions

- Tool functions run inside promise chains, where the current reactive
  domain is not reliable. Each function closes over its `session` and
  passes it explicitly to `insertUI()` and `removeUI()`. Component
  servers run inside `withReactiveDomain(session, ...)` so that
  `moduleServer()` binds to the correct session.
- [`shinychat::chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html)
  owns the streaming loop. It uses
  [`shiny::ExtendedTask`](https://rdrr.io/pkg/shiny/man/ExtendedTask.html),
  `stream_async()`, and `chat_append()`, so work in one session does not
  block other sessions. It handles cancellation, attachment input,
  greetings, and stream errors.
- `data` is a reactive passed to component servers. Code that runs
  during dispatch, such as `check()`, receives the current isolated
  value. This keeps the core independent of Shiny. Replay uses the same
  approach.
- `genui_server(id, ...)` is a module. When `chat_id` is supplied, it
  refers to the session that called the module because the app places
  `chat_ui()` next to
  [`genui_canvas()`](https://nanx.me/shinygenui/reference/genui_canvas.md).
  The call to `chat_server()` supplies that parent session explicitly
  and runs inside `withReactiveDomain(parent_session, ...)`: shinychat
  also uses the ambient domain for observers and asynchronous appends.
  With `chat_id = NULL`, the app developer can provide a different chat
  loop. The registered tools still use the correct session because they
  close over it.
- Every Shiny session must create its own ellmer `Chat`. Sharing a
  `Chat` between sessions would mix conversation history and tool
  functions from different users.

### shinychat integration

The package requires shinychat \>= 0.5.1 and uses `chat_ui()` with
`chat_server()`. There is one set of chat observers, owned by shinychat.
shinychat 0.5.1 in turn requires ellmer \>= 0.5.0.

- **Input and cancellation**: `chat_server()` enables the stop button
  and attachments automatically unless the UI opts out.
  Attachment-enabled submissions are lists of text and ellmer content
  objects; shinychat splices these into the model call. Attachments are
  model context and do not replace component `data`. Apps can disable
  uploads with `chat_ui(allow_attachments = FALSE)` or restrict them
  with a MIME allow-list.
- **Greetings**: `genui_server(greeting = )` supplies a static welcome
  message through shinychat’s greeting API. It is display-only and is
  dismissed after the first user message, rather than becoming a
  transcript entry. Empty greetings are omitted.
- **Tool results**: `tool_result_display()` builds the display metadata
  in the `extra` property of `ContentToolResult`. The title in a tool’s
  definition describes work in progress, such as “Rendering value_box”.
  The title of a result describes the completed operation, such as
  “Rendered value_box”. shinychat shows several calls to one tool as a
  group under a single title, which can be the title of the first
  result. A title therefore names the operation and never one instance.
  The instance id is the `label` of the result: it follows the title of
  a single call and tells the calls in a group apart.
- **Example layout**: the mtcars example uses the `toolbar_input` slot,
  ordering its prompts above the input. The manual browser test reads
  `.shiny-chat-messages` and the tool activity rows inside the chat
  container.

Conversation history is explicitly disabled with `history = FALSE`.
Restoring or branching an ellmer conversation without restoring its
canvas and registry would leave the model referring to missing or
unrelated instance ids. Supporting history requires coordinating
conversation changes with canvas trace replay.

### Text from the model in the chat

shinychat decides what is trusted by where content comes from. It
sanitizes raw HTML in the model’s messages: it removes frames, scripts,
and event handlers, and it stops styles from covering or moving parts of
the chat. This is the reason for requiring version 0.5.1, which
introduced it. Content that the app supplies is rendered as trusted HTML
and is not sanitized. That covers the greeting and, for a tool result,
its `title` and its `html` or `markdown` content.

A tool result can repeat text from the model. The result of
`update_component` lists the current arguments so that the model can
read them back. shinygenui therefore passes the body of every result as
`text`, which shinychat shows as plain text, and builds every result
with one helper, `tool_display()`. Titles contain only fixed wording and
component names, which
[`genui_component()`](https://nanx.me/shinygenui/reference/genui_component.md)
restricts to lowercase letters, digits, and underscores. The `label` is
an instance id, and shinychat shows it as plain text too.

A tool error has no display of its own, because ellmer builds the result
from the R condition. Its message quotes the value that dispatch
rejected. shinychat shows the failed call and the message as code blocks
inside sanitized content, under the title from the tool’s definition.

### Text from the model on the canvas

On the canvas, each component’s `ui` function decides how its arguments
are rendered. htmltools escapes a string that is placed in a tag, so a
component is safe unless it opts out.
[`htmltools::HTML()`](https://rstudio.github.io/htmltools/reference/HTML.html)
and [`shiny::markdown()`](https://rdrr.io/pkg/shiny/man/markdown.html)
opt out: both put raw HTML from the string into the page, where an event
handler can run a script. A component must not pass an argument to
either.

The starter `markdown_card` is the one component that formats text from
the model. It passes the text as a plain string to shinychat’s
`output_markdown_stream()`. shinychat treats a plain string as
untrusted, so the browser formats the markdown and applies the same
sanitization as for the model’s messages in the chat. This works on a
canvas without a chat, such as one rebuilt by
[`genui_replay()`](https://nanx.me/shinygenui/reference/genui_replay.md),
because the element brings shinychat’s dependencies with it.
[`?genui_component`](https://nanx.me/shinygenui/reference/genui_component.md)
tells component authors to do the same.

## Confirmed scope

- The model can only emit tool calls. A restricted R language is a
  possible milestone 5 feature, not part of version 0.1.
- Components appear on a canvas next to the chat. Placing components
  inside chat messages is a possible milestone 5 feature.
- Version 0.1 supports interactive inputs inside components. Reactivity
  between components is not supported, though the registry keeps the
  hook described above.
- The trace never records values from embedded inputs. Replay restores
  their defaults.
- ellmer provides support for multiple model providers. Examples use
  `chat_openai()` by default.

## Open questions

- If catalogs grow, should each component get its own update tool, such
  as `update_<name>`? This would let the provider validate the full
  update schema but would add one tool for every component. Version 0.1
  uses one `update_component` tool and validates its arguments in
  dispatch.
- An update drops an argument when its JSON value is `null`. This
  currently resets that argument to its default. Is that the behavior we
  want to promise?
- Version 0.1 uses a responsive CSS grid and allows each component to
  suggest a `width`. A later version might let the model choose column
  spans or use a more capable layout system.
- The design assumes one stream in progress for each session. shinychat
  prevents another input in normal use, but the package does not prevent
  an app developer from starting two streams whose tool calls
  interleave.
