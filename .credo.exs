# Credo catches mistakes and needless work here, not house style: the rules
# below that are only about shape are off.
%{
  configs: [
    %{
      name: "default",
      files: %{included: ["lib/", "test/", "config/", "mix.exs"]},
      strict: true,
      checks: %{
        disabled: [
          {Credo.Check.Design.AliasUsage, []},
          {Credo.Check.Readability.AliasOrder, []},
          {Credo.Check.Refactor.Nesting, []},
          {Credo.Check.Refactor.CyclomaticComplexity, []},
          {Credo.Check.Refactor.NegatedConditionsWithElse, []},
          {Credo.Check.Readability.WithSingleClause, []},
          {Credo.Check.Readability.StringSigils, []},
          {Credo.Check.Readability.LargeNumbers, []}
        ]
      }
    }
  ]
}
