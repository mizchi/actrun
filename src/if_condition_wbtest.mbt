///|
fn operator_expression_for_test(text : String) -> String? {
  evaluate_operator_expression(
    text,
    new_if_condition_context(env_context={ "EMPTY": "", "NAME": "ocean" }, github_context={
      "ref": "refs/heads/main",
    }),
  )
}

///|
test "evaluate_operator_expression: || and && give an operand, as in GitHub" {
  @debug.debug_inspect(
    operator_expression_for_test("env.EMPTY || 'fallback'"),
    content=(
      #|Some("fallback")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("env.NAME || 'fallback'"),
    content=(
      #|Some("ocean")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("env.EMPTY && 'yes'"),
    content=(
      #|Some("")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test(
      "(github.ref == 'refs/heads/main') && 'latest' || 'dev'",
    ),
    content=(
      #|Some("latest")
    ),
  )
}

///|
test "evaluate_operator_expression: comparisons and ! are booleans" {
  @debug.debug_inspect(
    operator_expression_for_test("github.ref == 'refs/heads/main'"),
    content=(
      #|Some("true")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("env.NAME != 'ocean'"),
    content=(
      #|Some("false")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("!env.EMPTY"),
    content=(
      #|Some("true")
    ),
  )
}

///|
test "evaluate_operator_expression: leaves expressions without a top-level operator" {
  @debug.debug_inspect(
    operator_expression_for_test("github.ref"),
    content="None",
  )
  @debug.debug_inspect(
    operator_expression_for_test("format('{0} == {1}', env.NAME, 'x')"),
    content="None",
  )
  // matrix.* is expanded before the run; the evaluator does not know it
  @debug.debug_inspect(
    operator_expression_for_test("matrix.os == 'linux'"),
    content="None",
  )
}

///|
test "evaluate_operator_expression: comparison operands are expressions" {
  @debug.debug_inspect(
    operator_expression_for_test("(env.NAME || 'fallback') == 'ocean'"),
    content=(
      #|Some("true")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("(env.EMPTY || 'fallback') == 'fallback'"),
    content=(
      #|Some("true")
    ),
  )
}

///|
test "evaluate_operator_expression: number literals keep their truthiness" {
  @debug.debug_inspect(
    operator_expression_for_test("0 || 'fallback'"),
    content=(
      #|Some("fallback")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("!0"),
    content=(
      #|Some("true")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("'0' || 'fallback'"),
    content=(
      #|Some("0")
    ),
  )
  @debug.debug_inspect(
    operator_expression_for_test("1 == '1'"),
    content=(
      #|Some("true")
    ),
  )
}

///|
test "function arguments are expressions" {
  let ctx = new_if_condition_context(env_context={
    "EMPTY": "",
    "NAME": "ocean",
  })
  @debug.debug_inspect(
    evaluate_operator_expression(
      "contains(env.EMPTY || 'fallback', 'fallback') && 'yes' || 'no'", ctx,
    ),
    content=(
      #|Some("yes")
    ),
  )
  @debug.debug_inspect(
    evaluate_string_function_expression("format('{0}!', env.EMPTY || 'x')", ctx),
    content=(
      #|Some("x!")
    ),
  )
  @debug.debug_inspect(
    evaluate_string_function_expression(
      "case(env.NAME == 'ocean', 'yes', 'no')", ctx,
    ),
    content=(
      #|Some("yes")
    ),
  )
  // plain arguments as before
  @debug.debug_inspect(
    evaluate_string_function_expression("startsWith(env.NAME, 'oc')", ctx),
    content=(
      #|Some("true")
    ),
  )
}
