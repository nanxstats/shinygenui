# The Shiny executor: applies plans from genui_dispatch() to a live session.
#
# One engine per genui_server() (and per genui_replay()) call. It owns the
# session-scoped registry and performs all DOM work. Tool implementations
# close over the engine; because tool calls fire inside ellmer's async
# promise chains where the ambient reactive domain is unreliable, every
# insertUI()/removeUI() gets `session` explicitly, and component servers run
# under shiny::withReactiveDomain() so moduleServer() binds to the right
# scope.
GenuiEngine <- R6::R6Class(
  "GenuiEngine",
  public = list(
    registry = NULL,
    initialize = function(catalog, session, data = NULL) {
      check_catalog(catalog)
      private$catalog <- catalog
      private$session <- session
      private$data <- data %||% function() NULL
      self$registry <- GenuiRegistry$new()
    },

    # Full pipeline for one model-issued call: validate + plan, execute
    # against the DOM and registry, and describe the outcome to the model.
    # Errors (validation or rendering) propagate; ellmer converts them into
    # tool errors for the model, and the session never sees them. Failures
    # are logged on the way out without being caught.
    handle = function(call) {
      call <- as_genui_call(call)
      withCallingHandlers(
        {
          plan <- genui_dispatch(
            private$catalog,
            call,
            self$registry,
            data = private$current_data()
          )
          self$execute(plan)
          log_plan(plan)
          plan_tool_result(plan)
        },
        error = function(e) log_failure(call, e)
      )
    },

    # Read-only view for the get_canvas_state tool: instances with their
    # current args plus the live values of embedded inputs. Not recorded in
    # the trace (reads are not part of the spec of record); embedded input
    # values are surfaced here precisely because they are ephemeral and
    # never in the trace.
    canvas_state = function() {
      snapshot <- self$registry$snapshot()$instances
      state <- lapply(names(snapshot), function(id) {
        instance <- snapshot[[id]]
        drop_nulls(list(
          id = id,
          component = instance$component,
          args = instance$args,
          parent_id = instance$parent_id,
          inputs = private$instance_inputs(id)
        ))
      })

      value <- if (length(state) == 0) {
        "The canvas is empty."
      } else {
        to_json_compact(state)
      }
      ellmer::ContentToolResult(
        value = value,
        extra = list(
          display = tool_display(
            title = "Read canvas state",
            text = sprintf("Read %d instance(s).", length(state))
          )
        )
      )
    },
    execute = function(plan) {
      switch(plan$action,
        create = private$execute_create(plan),
        update = private$execute_update(plan),
        remove = private$execute_remove(plan),
        clear = private$execute_clear(plan),
        genui_abort("Unknown plan action {.val {plan$action}}.")
      )
      invisible(plan)
    }
  ),
  private = list(
    catalog = NULL,
    session = NULL,
    data = NULL,

    # Live values of an instance's embedded inputs, read off the module
    # session (child module inputs are named "<instance id>-<input>").
    # Values that cannot be serialized to JSON are dropped.
    instance_inputs = function(id) {
      input <- private$session$input
      names <- shiny::isolate(names(input)) %||% character()
      prefix <- paste0(id, "-")
      names <- names[startsWith(names, prefix)]
      if (length(names) == 0) {
        return(NULL)
      }
      values <- lapply(names, function(name) {
        tryCatch(
          {
            value <- shiny::isolate(input[[name]])
            jsonlite::toJSON(value, auto_unbox = TRUE, null = "null")
            value
          },
          error = function(e) NULL
        )
      })
      names(values) <- substring(names, nchar(prefix) + 1L)
      values <- drop_nulls(values)
      if (length(values) == 0) NULL else values
    },
    current_data = function() {
      if (is.function(private$data)) {
        shiny::isolate(private$data())
      } else {
        private$data
      }
    },
    canvas_selector = function() {
      paste0("#", private$session$ns("canvas"))
    },
    shell_dom_id = function(id) {
      private$session$ns(paste0("shell-", id))
    },
    target_selector = function(parent_id) {
      if (is.null(parent_id)) {
        private$canvas_selector()
      } else {
        # Containers render a slot element with id NS(<module id>, "slot").
        paste0("#", private$session$ns(paste0(parent_id, "-slot")))
      }
    },
    build_shell = function(component, plan) {
      htmltools::div(
        id = private$shell_dom_id(plan$id),
        class = paste0("genui-shell genui-width-", component$width),
        `data-genui-component` = component$name,
        component$ui(private$session$ns(plan$id), plan$args)
      )
    },
    run_component_server = function(component, plan) {
      if (is.null(component$server)) {
        return(NULL)
      }
      shiny::withReactiveDomain(
        private$session,
        component$server(plan$id, plan$args, private$data)
      )
    },
    execute_create = function(plan) {
      component <- catalog_get(private$catalog, plan$component)
      shell <- private$build_shell(component, plan)
      shiny::insertUI(
        selector = private$target_selector(plan$parent_id),
        where = "beforeEnd",
        ui = shell,
        immediate = TRUE,
        session = private$session
      )
      handles <- tryCatch(
        private$run_component_server(component, plan),
        error = function(e) {
          # Keep DOM and registry consistent: a failed module never leaves a
          # half-rendered shell behind, and the error goes back to the model.
          shiny::removeUI(
            selector = paste0("#", private$shell_dom_id(plan$id)),
            immediate = TRUE,
            session = private$session
          )
          stop(e)
        }
      )
      self$registry$apply(plan)
      self$registry$set_handles(plan$id, handles)
    },
    execute_update = function(plan) {
      component <- catalog_get(private$catalog, plan$component)
      # Building the new UI first means arg-dependent render errors leave the
      # existing instance untouched.
      ui <- component$ui(private$session$ns(plan$id), plan$args)
      # Destroys the old observers (held in the registry), records the merged
      # args, and appends the trace entry.
      self$registry$apply(plan)
      shell_selector <- paste0("#", private$shell_dom_id(plan$id))
      shiny::removeUI(
        selector = paste0(shell_selector, " > *"),
        multiple = TRUE,
        immediate = TRUE,
        session = private$session
      )
      shiny::insertUI(
        selector = shell_selector,
        where = "beforeEnd",
        ui = ui,
        immediate = TRUE,
        session = private$session
      )
      # Same module id as before: outputs re-register over the old ones, and
      # embedded inputs come back at their defaults (documented v0.1
      # semantics).
      handles <- private$run_component_server(component, plan)
      self$registry$set_handles(plan$id, handles)
    },
    execute_remove = function(plan) {
      self$registry$apply(plan)
      # Children live inside the parent shell, so removing the top shell
      # removes the whole subtree; observers were destroyed leaf-first by the
      # registry.
      shiny::removeUI(
        selector = paste0("#", private$shell_dom_id(plan$id)),
        immediate = TRUE,
        session = private$session
      )
    },
    execute_clear = function(plan) {
      self$registry$apply(plan)
      shiny::removeUI(
        selector = paste0(private$canvas_selector(), " > .genui-shell"),
        multiple = TRUE,
        immediate = TRUE,
        session = private$session
      )
    }
  )
)

# Describe an executed plan to the model. The instance id is load-bearing:
# it is how the model addresses the component in later update/remove calls.
plan_tool_result <- function(plan) {
  value <- switch(plan$action,
    create = sprintf(
      "Created component instance \"%s\" (%s)%s. Refer to it by id \"%s\" in update_component or remove_component.",
      plan$id,
      plan$component,
      if (!is.null(plan$parent_id)) sprintf(" inside container \"%s\"", plan$parent_id) else "",
      plan$id
    ),
    update = sprintf(
      "Updated instance \"%s\" (%s) in place. Current arguments: %s",
      plan$id,
      plan$component,
      to_json_compact(plan$args)
    ),
    remove = if (length(plan$ids) > 1) {
      sprintf(
        "Removed instance \"%s\" and its %d child instance(s) (%s).",
        plan$id,
        length(plan$ids) - 1L,
        paste(setdiff(plan$ids, plan$id), collapse = ", ")
      )
    } else {
      sprintf("Removed instance \"%s\".", plan$id)
    },
    clear = if (length(plan$ids) > 0) {
      sprintf("Cleared the canvas; removed %d instance(s).", length(plan$ids))
    } else {
      "The canvas was already empty."
    }
  )

  # shinychat shows a group of calls to one tool under a single title, so the
  # title names the operation and the label names the instance.
  title <- switch(plan$action,
    create = sprintf("Rendered %s", plan$component),
    update = "Updated component",
    remove = "Removed component",
    clear = "Cleared canvas"
  )

  ellmer::ContentToolResult(
    value = value,
    extra = list(
      # `[[` because `$` would partially match the `ids` of a clear plan.
      display = tool_display(title = title, text = value, label = plan[["id"]])
    )
  )
}

# How a tool result appears in the chat. shinychat sanitizes the model's own
# text, but it renders the `title`, `html`, and `markdown` of a tool result as
# trusted HTML. A result can repeat text the model supplied, such as the
# arguments of an update, so the body is always passed as `text`, which
# shinychat shows as plain text. The title holds only fixed wording and
# component names from the catalog. `label` identifies one call in the
# activity row and is also shown as plain text.
tool_display <- function(title, text, label = NULL) {
  shinychat::tool_result_display(
    title = title,
    text = text,
    label = label,
    show_request = FALSE
  )
}
