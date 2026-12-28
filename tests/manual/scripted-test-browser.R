# Scripted browser test: checks how the chat displays tool calls and text
# from the model, and how markdown_card renders text from the model on the
# canvas. A script takes the place of the model (see scripted-app/app.R), so
# there is no LLM, API key, or network. The checks cover behavior that lives
# in shinychat's JavaScript, which testthat cannot see. Run it when shinychat
# or ellmer changes. Needs Google Chrome.
# Run from the package root: Rscript tests/manual/scripted-test-browser.R

stopifnot(file.exists("DESCRIPTION"))
Sys.setenv(NOT_CRAN = "true")

pass <- function(ok, label) {
  cat(sprintf("[%s] %s\n", if (isTRUE(ok)) "PASS" else "FAIL", label))
  if (!isTRUE(ok)) assign("failures", get("failures", globalenv()) + 1L, globalenv())
  invisible(ok)
}
failures <- 0L

app <- shinytest2::AppDriver$new(
  "tests/manual/scripted-app",
  name = "scripted-browser",
  load_timeout = 60000,
  timeout = 30000,
  view = FALSE
)
cat("shinychat", as.character(utils::packageVersion("shinychat")), "\n")

send <- function(msg) {
  cat("\n=== USER:", msg, "\n")
  app$run_js(sprintf(
    'Shiny.setInputValue("chat_user_input", %s, {priority: "event"})',
    jsonlite::toJSON(msg, auto_unbox = TRUE)
  ))
}
wait_for_chat_text <- function(text) {
  app$wait_for_js(sprintf(
    '(document.querySelector("#chat .shiny-chat-messages")?.textContent ?? "").includes(%s)',
    jsonlite::toJSON(text, auto_unbox = TRUE)
  ), timeout = 30000)
}
in_page <- function(selector) {
  app$get_js(sprintf(
    "!!document.querySelector(%s)",
    jsonlite::toJSON(selector, auto_unbox = TRUE)
  ))
}
texts <- function(selector) {
  unlist(app$get_js(sprintf(
    'Array.from(document.querySelectorAll(%s)).map(e => e.innerText.replace(/\\s+/g, " ").trim())',
    jsonlite::toJSON(selector, auto_unbox = TRUE)
  )))
}
click_all <- function(selector) {
  app$run_js(sprintf(
    "document.querySelectorAll(%s).forEach(e => e.click())",
    jsonlite::toJSON(selector, auto_unbox = TRUE)
  ))
  Sys.sleep(1)
}
group_rows <- "#chat .shiny-chat-tool-group__row"
call_rows <- "#chat .shiny-chat-tool-call-row__summary"

wait_for_chat_text("follows a script")

# Turn 1: two calls to one tool, which shinychat groups, and a single call.
send("Build the view.")
wait_for_chat_text("and a plot.")
app$wait_for_js('document.querySelectorAll("#canvas-canvas .genui-shell").length === 3', timeout = 30000)
Sys.sleep(1)
rows <- texts(group_rows)
cat("activity rows:", paste(rows, collapse = " | "), "\n")
pass(length(rows) == 2, "calls to one tool share an activity row")
pass(
  grepl("^Render(ed|ing) value_box", rows[1]) && !grepl("c[0-9]", rows[1]),
  "the title of a group names the operation, not one instance"
)
pass(
  grepl("^Rendered scatter_plot ?: c3$", rows[2]),
  "a single call shows the result title and the instance id"
)
click_all(group_rows)
pass(
  identical(texts(call_rows), c("c1", "c2")),
  "the calls in a group are labelled with their instance ids"
)

# Turn 2: the model sends raw HTML, in its own text and in tool arguments
# that the result of update_component repeats.
send("Rename the boxes.")
wait_for_chat_text("Finished.")
Sys.sleep(1)
pass(
  in_page("#chat #message-b") && !in_page("#chat #message-frame"),
  "shinychat sanitizes raw HTML in the model's text"
)

click_all(paste0(group_rows, "[aria-expanded=false]"))
pass(
  identical(texts(call_rows), c("c1", "c2", "c1", "c2")),
  "the calls in a group of updates are labelled with their instance ids"
)
click_all(paste0(call_rows, "[aria-expanded=false]"))
bodies <- texts("#chat .shiny-tool-result__result")
pass(length(bodies) == 5, "every tool result is open for inspection")
pass(
  !in_page("#chat #result-b") && !in_page("#chat #result-frame"),
  "HTML in a tool result is not rendered"
)
pass(
  any(grepl("<iframe id=result-frame", bodies, fixed = TRUE)),
  "the result shows the HTML as text"
)
pass(
  any(grepl("**Peak** HP", bodies, fixed = TRUE)),
  "the result is not formatted as markdown"
)
rows <- texts(group_rows)
pass(
  grepl("^Updat(ed|ing) component", rows[3]) && !grepl("c[0-9]", rows[3]),
  "a group of updates is not titled with one instance id"
)

# Turn 3: a call fails. The error message quotes the rejected value, which
# is raw HTML, and shinychat shows the failed call next to it.
send("Add a box for weight.")
wait_for_chat_text("could not be added.")
Sys.sleep(1)
rows <- texts(group_rows)
pass(
  length(rows) == 4 && grepl("^Rendering value_box ?failed$", rows[4]),
  "a failed call keeps the title of its tool and is marked as failed"
)
click_all(paste0(group_rows, "[aria-expanded=false]"))
pass(
  !in_page("#chat #error-b") && !in_page("#chat #error-frame"),
  "HTML in a tool error is not rendered"
)
shows_html <- function(selector) {
  any(grepl("<iframe id=error-frame", texts(selector), fixed = TRUE))
}
pass(
  shows_html("#chat .shiny-tool-result__result") &&
    shows_html("#chat .shiny-tool-result__request"),
  "the error and the failed call show the HTML as text"
)

# Turn 4: markdown_card renders text from the model on the canvas. The text
# has markdown, raw HTML, an image with an error handler, and a script link.
send("Add a note.")
wait_for_chat_text("Added a note.")
note <- "#canvas-canvas [data-genui-component=markdown_card]"
wait_for_element <- function(selector) {
  app$wait_for_js(sprintf(
    "!!document.querySelector(%s)",
    jsonlite::toJSON(selector, auto_unbox = TRUE)
  ), timeout = 30000)
}
wait_for_element(paste(note, "strong"))
Sys.sleep(2)
pass(
  identical(texts(paste(note, "strong")), "average"),
  "the note card formats markdown"
)
pass(
  in_page("#card-b") && !in_page("#card-frame") &&
    !in_page(paste(note, "[onerror]")),
  "the note card removes frames and event handlers from raw HTML"
)
pass(
  is.null(app$get_js("window.cardProbe ?? null")) &&
    !in_page(paste(note, "a[href^=javascript]")),
  "the note card runs no script from an event handler or a link"
)

# Turn 5: an update replaces the note in place.
send("Revise the note.")
wait_for_chat_text("Revised the note.")
wait_for_element(paste(note, "em"))
pass(
  identical(texts(paste(note, ".card-body")), "Now revised."),
  "an updated note card shows only its new text"
)

app$stop()
cat(sprintf("\n== scripted browser test: %d failure(s)\n", failures))
quit(status = if (failures > 0) 1L else 0L)
