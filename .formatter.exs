dsl = [
  field: 2,
  field: 3,
  command: 1,
  command: 2,
  ability: 1,
  ability: 2,
  law: 1,
  law: 2,
  runtime: 1,
  runtime: 2,
  mission: 2,
  space: 2,
  clock: 1,
  actor: 1,
  visibility: 1,
  belongs_to: 1,
  has_many: 1,
  model: 1,
  sprite: 1,
  animation: 2,
  sound: 2,
  emits: 2,
  trait: 1,
  extension: 1,
  ruleset: 2,
  targets: 1,
  modifier: 3,
  priority: 1,
  reacts_to: 2,
  reacts_to: 1
]

[
  inputs: ["{mix,.formatter,.credo}.exs", "{config,lib,test,examples,bench}/**/*.{ex,exs}"],
  locals_without_parens: dsl,
  export: [locals_without_parens: dsl]
]
