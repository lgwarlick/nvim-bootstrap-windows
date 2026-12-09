# PSScriptAnalyzer settings for the files under tests/ only (ADR-027). Code outside tests/ uses the default rules.
# Every exclusion states why. Suppress anything else per function, with a justification.
@{
    ExcludeRules = @(
        # Pester shares variables set in BeforeAll and BeforeEach with the It blocks that use them. The analyzer
        # sees each script block on its own, so it reports those variables as assigned but never used.
        'PSUseDeclaredVarsMoreThanAssignments'
    )
}
