# How a tool result appears in the chat. shinychat sanitizes the model's own
# messages, but it renders the title of a tool result, and any `html` or
# `markdown` content, as trusted HTML. A result can repeat text the model
# supplied, so that text must reach shinychat only in plain-text fields.

plan_result <- function(registry, tool, args = list()) {
  plan <- apply_call(registry, test_catalog(), tool, args)
  shinygenui:::plan_tool_result(plan)
}

display_of <- function(result) {
  attr(result, "extra", exact = TRUE)$display
}

# The block shinychat sends to the browser for a result. shinychat needs the
# request the result answers, which ellmer attaches during a real call.
chat_block <- function(result) {
  withr::local_options(shinychat.tool_display = "rich")
  attr(result, "request") <- ellmer::ContentToolRequest(
    id = "call_1",
    name = "not_used",
    arguments = list()
  )
  shinychat::contents_shinychat(result)
}

test_that("every result is shown as plain text", {
  registry <- GenuiRegistry$new()
  results <- list(
    plan_result(registry, "value_box", list(title = "A", column = "mpg")),
    plan_result(registry, "update_component", list(id = "c1", args = list(title = "B"))),
    plan_result(registry, "remove_component", list(id = "c1")),
    plan_result(registry, "clear_canvas")
  )
  for (result in results) {
    display <- display_of(result)
    expect_s3_class(display, "shinychat_tool_result_display")
    expect_identical(display$text, attr(result, "value"))
    expect_false(any(c("html", "markdown") %in% names(display)))
    expect_false(display$show_request)
    expect_identical(chat_block(result)$value_type, "text")
  }
})

test_that("text from the model reaches the chat only as plain text", {
  payload <- "<iframe src=x></iframe> **not bold**"
  registry <- GenuiRegistry$new()
  plan_result(registry, "value_box", list(title = "A", column = "mpg"))
  result <- plan_result(
    registry,
    "update_component",
    list(id = "c1", args = list(title = payload))
  )
  block <- chat_block(result)
  # The result repeats the argument for the model, and the user sees the
  # same text, neither rendered as HTML nor formatted as markdown.
  expect_match(block$value, "<iframe src=x>", fixed = TRUE)
  expect_match(block$value, "**not bold**", fixed = TRUE)
  expect_identical(block$value, attr(result, "value"))
  expect_identical(block$value_type, "text")
  expect_identical(block$title, "Updated component")
  expect_identical(block$label, "c1")
})

test_that("the title names the operation and the label names the instance", {
  registry <- GenuiRegistry$new()
  created <- display_of(
    plan_result(registry, "value_box", list(title = "A", column = "mpg"))
  )
  expect_identical(created$title, "Rendered value_box")
  expect_identical(created$label, "c1")

  updated <- display_of(
    plan_result(registry, "update_component", list(id = "c1", args = list(title = "B")))
  )
  expect_identical(updated$title, "Updated component")
  expect_identical(updated$label, "c1")

  removed <- display_of(plan_result(registry, "remove_component", list(id = "c1")))
  expect_identical(removed$title, "Removed component")
  expect_identical(removed$label, "c1")
})

test_that("clearing the canvas has no label", {
  registry <- GenuiRegistry$new()
  plan_result(registry, "value_box", list(title = "A", column = "mpg"))
  plan_result(registry, "value_box", list(title = "B", column = "hp"))
  # A clear plan has `ids` but no `id`; `plan$id` would partially match it.
  cleared <- display_of(plan_result(registry, "clear_canvas"))
  expect_identical(cleared$title, "Cleared canvas")
  expect_false("label" %in% names(cleared))
})
