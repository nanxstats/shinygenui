# App driven by scripted-test-browser.R. A script takes the place of the
# model: `stream_async()` yields text, tool requests, and the results or
# errors of the real shinygenui tools, in the order ellmer yields them for
# `stream = "content"`. No LLM, API key, or network is involved.
# shinytest2 runs this with the app directory as the working directory, so
# the package root is three levels up.
pkgload::load_all("../../..", quiet = TRUE)

library(shiny)
library(bslib)

# Raw HTML that a model could send. It has no quotes, so that it is still
# HTML after it has been encoded as JSON.
probe <- function(prefix) {
  sprintf(
    "<b id=%s-b>bold</b><iframe id=%s-frame src=about:blank></iframe>",
    prefix, prefix
  )
}

tool_call <- function(name, ...) {
  list(name = name, arguments = list(...))
}

# One element per user message. A string is text from the model, and a list
# is one round of tool calls.
turns <- list(
  list(
    "Building the view. ",
    list(
      tool_call("value_box", title = "Average MPG", column = "mpg", agg = "mean"),
      tool_call("value_box", title = "Max HP", column = "hp", agg = "max"),
      tool_call("scatter_plot", x = "hp", y = "mpg")
    ),
    "Built two value boxes and a plot."
  ),
  list(
    list(
      tool_call(
        "update_component",
        id = "c1",
        args = as.character(jsonlite::toJSON(
          list(title = paste("MPG", probe("result"))),
          auto_unbox = TRUE
        ))
      ),
      tool_call("update_component", id = "c2", args = "{\"title\": \"**Peak** HP\"}")
    ),
    paste("Renamed both boxes.", probe("message"), "Finished.")
  ),
  list(
    # This call fails, and the error message repeats the rejected value.
    list(
      tool_call("value_box", title = "Weight", column = probe("error"), agg = "mean")
    ),
    "The box could not be added."
  ),
  list(
    # markdown_card renders its text on the canvas. The text is markdown with
    # raw HTML, an image whose error handler would run a script, and a link
    # that would run a script.
    list(
      tool_call(
        "markdown_card",
        title = "Note",
        text = paste(
          "The **average** is 20.09 mpg.",
          probe("card"),
          "<img src=\"x\" onerror=\"window.cardProbe = 1\">",
          "[link](javascript:window.cardProbe=2)",
          sep = "\n\n"
        )
      )
    ),
    "Added a note."
  ),
  list(
    list(tool_call("update_component", id = "c4", args = "{\"text\": \"Now *revised*.\"}")),
    "Revised the note."
  )
)

scripted_stream <- coro::async_generator(function(chat, steps) {
  for (step in steps) {
    if (is.character(step)) {
      for (chunk in strsplit(step, "(?<= )", perl = TRUE)[[1]]) {
        yield(ellmer::ContentText(chunk))
      }
      next
    }

    # ellmer yields every request of a round before the first result.
    tools <- chat$get_tools()
    requests <- lapply(seq_along(step), function(i) {
      ellmer::ContentToolRequest(
        id = sprintf("call_%s_%d", rlang::hash(step), i),
        name = step[[i]]$name,
        arguments = step[[i]]$arguments,
        tool = tools[[step[[i]]$name]]
      )
    })
    for (request in requests) {
      yield(request)
    }
    await(coro::async_sleep(0.5))
    for (i in seq_along(step)) {
      # Like ellmer, turn an error from a tool into an error result.
      result <- tryCatch(
        do.call(tools[[step[[i]]$name]], step[[i]]$arguments),
        error = function(e) ellmer::ContentToolResult(error = e)
      )
      attr(result, "request") <- requests[[i]]
      yield(result)
    }
  }
})

ui <- page_sidebar(
  title = "scripted chat",
  sidebar = sidebar(
    width = 380,
    open = "always",
    shinychat::chat_ui("chat", height = "100%", fill = TRUE)
  ),
  genui_canvas("canvas")
)

server <- function(input, output, session) {
  catalog <- genui_catalog(genui_components_bslib(data = mtcars))
  chat <- ellmer::chat_openai(
    model = "not-used",
    credentials = function() list(api_key = "not-used"),
    echo = "none"
  )
  turn <- 0L
  rlang::env_binding_unlock(chat, "stream_async")
  chat$stream_async <- function(...) {
    turn <<- turn + 1L
    scripted_stream(chat, turns[[turn]])
  }
  rlang::env_binding_lock(chat, "stream_async")

  genui_server(
    "canvas",
    catalog = catalog,
    chat = chat,
    data = reactive(mtcars),
    chat_id = "chat",
    greeting = "Hi! This chat follows a script."
  )
}

shinyApp(ui, server)
