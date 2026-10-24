require "./project_nominal_index_types"
require "./project_declaration_inventory_types"
require "./project_call_site_types"
require "./project_nominal_input_validator"
require "./project_nominal_event_replay"
require "./project_nominal_snapshot"
require "./project_nominal_query"

module AdamasV2
  class ProjectNominalIndexBuilder
    def self.build(
      parsed : ParsedSourceSnapshot,
      budget : ProjectNominalIndexBudget,
    ) : ProjectNominalIndexBuildResult
      case validation = ProjectNominalInputValidator.validate(parsed, budget)
      when ProjectNominalInputValid
        case replay_result = ProjectNominalEventReplay.replay(validation.input, budget)
        when ProjectNominalReplayComplete
          ProjectNominalIndexed.new(ProjectNominalIndexSnapshot.seal(validation.input, replay_result.replay))
        when ProjectNominalReplayConflict
          diagnostics = [] of ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic
          replay_result.diagnostics.each { |diagnostic| diagnostics << diagnostic }
          ProjectNominalRejected.new(diagnostics)
        when ProjectNominalReplayBudgetExceeded
          ProjectNominalUnavailable.new(ProjectNominalUnavailableReason::BudgetExceeded, replay_result.message)
        when ProjectNominalReplayInvalid
          ProjectNominalRejected.new([
            ProjectNominalInputDiagnostic.new(replay_result.code, replay_result.message),
          ] of ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic)
        else
          ProjectNominalRejected.new([
            ProjectNominalInputDiagnostic.new("MalformedReplay", "project registration replay failed"),
          ] of ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic)
        end
      when ProjectNominalInputUnavailable
        ProjectNominalUnavailable.new(validation.reason, validation.message)
      when ProjectNominalInputRejected
        ProjectNominalRejected.new([
          validation.diagnostic,
        ] of ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic)
      else
        ProjectNominalRejected.new([
          ProjectNominalInputDiagnostic.new("MalformedProjectSnapshot", "project input validation failed"),
        ] of ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic)
      end
    rescue ArgumentError | IndexError | OverflowError
      ProjectNominalRejected.new([
        ProjectNominalInputDiagnostic.new("MalformedProjectSnapshot", "project nominal index could not be sealed"),
      ] of ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic)
    end
  end
end
