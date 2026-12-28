## ADDED Requirements

### Requirement: Reviewed cold-page retention

The provider SHALL bind optional reviewed eviction to the active provider instance, resolved workspace, project and exact latest page versions.

#### Scenario: Candidate set drifts

- **WHEN** the confirmed digest no longer matches the current plan
- **THEN** the route rejects the request before any eviction

#### Scenario: Candidate changes during apply

- **WHEN** a planned page version stops being latest after preflight
- **THEN** the operation preserves the replacement and reports the skipped item

#### Scenario: Unsupported retention pass

- **WHEN** another configured or eligible pass cannot be bound to exact reviewed targets
- **THEN** preview reports unavailable apply and the reviewed route performs no mutation
