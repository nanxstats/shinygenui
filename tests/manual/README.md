# Manual tests

testthat never runs these. Run them yourself from the **package root**.
Each script prints `[PASS]`/`[FAIL]` lines and exits nonzero on any failure.

## Live tests

Opt-in acceptance tests that talk to a real LLM:

```sh
Rscript tests/manual/live-test-grounded.R   # acceptance scenarios 1-3, 5 + get_canvas_state
Rscript tests/manual/live-test-errors.R     # scenario 4: tool-error recovery + clear_canvas
Rscript tests/manual/live-test-browser.R    # headless-Chrome run of the real streaming app
```

Requirements:

- A `.env` file at the package root containing all three required values:

  ```dotenv
  OPENAI_API_KEY=<your-api-key>
  SHINYGENUI_MODEL=<model-id>
  SHINYGENUI_EFFORT=<reasoning-effort>
  ```

  The file is gitignored and Rbuildignored. The scripts load it with
  `readRenviron(".env")`.
- The browser test additionally needs Google Chrome and the shinytest2 +
  chromote packages; it sets `NOT_CRAN` itself and writes
  `live-app-final.png` (gitignored) next to the scripts.

Timing note for assertions: components land on the canvas *while* the model
is still streaming narration (progressive rendering). Any check that the
chat is quiet must first wait for the in-flight stream to finish.

## Scripted browser test

```sh
Rscript tests/manual/scripted-test-browser.R   # how the chat displays tool calls and model text
```

This test does not talk to an LLM and needs no `.env` file. A script in
`scripted-app/app.R` takes the place of the model and calls the real tools,
and headless Chrome renders the chat. It checks what only a browser can
show: that shinychat sanitizes raw HTML in the model's text, that a tool
result or a tool error shows text from the model as plain text, how
activity rows are titled and labelled, and that `markdown_card` sanitizes
its text on the canvas. Run it when shinychat or ellmer changes. It needs
Google Chrome and the shinytest2 + chromote packages.
