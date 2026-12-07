# Extracted setup/apply contract fixtures

These two Go test sources are inputs to the external AST-extraction runner originally located at `verification/restoration-refill-20261028/go-setup`, not tests of the compiled production core. Their imports under `setupfixture.invalid/contract/boundaries/` are synthetic boundary implementations supplied by that runner.

They live under `testdata` because `go mod tidy`, including the tidy invoked by `gomobile bind`, examines imports in ordinary package test files even when their custom build tag is not enabled. Keeping these fixtures in the root core package prevents the Android binding module from resolving dependencies.

An external runner must read these inputs from `core/testdata/setup_apply_fixtures/` instead of `core/`. The extraction runner and its synthetic module are not included in this repository; moving the inputs is not evidence that the extracted contracts pass. Root `go test` and the Android binding build intentionally do not execute them. Do not remove their assertions or restore their synthetic imports to the production package to make a checker run.
