// Azure Monitor workbook: cost per business unit of the agents (T-38, FR-20) and the checks of lineage, ingestion runs
// and Defender for Cloud recommendations (FR-19). The queries live in infra/workbooks/agent-cost/; the cost queries read
// the launch spans of the runner in the Log Analytics workspace behind Application Insights.

@description('Region of the workbook.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Display name of the workbook (naming rule of design doc 2.1). The resource name is a GUID derived from it.')
param displayName string

@description('Log Analytics workspace that holds the Application Insights data (AppDependencies).')
param workspaceId string

@description('Resource groups whose Defender for Cloud recommendations are listed.')
param resourceGroupNames array

@description('Unit prices per model deployment: { deployment, inputUsdPer1M, outputUsdPer1M } (numbers as strings).')
param modelPrices array

// The agent-to-deployment map is the runner's own setting, so the workbook prices the deployment the runner calls.
var agentConfig = loadJsonContent('../../src/agentrun/config/agents.json')
var agentModelRows = map(items(agentConfig.agents), a => '"${a.key}", "${any(a.value).?model ?? agentConfig.defaults.model}"')
var priceRows = map(modelPrices, p => '"${p.deployment}", ${p.inputUsdPer1M}, ${p.outputUsdPer1M}')
var costBase = replace(replace(loadTextContent('../workbooks/agent-cost/cost-base.kql'),
  '{{PRICES}}', join(priceRows, ',\n')),
  '{{AGENT_MODELS}}', join(agentModelRows, ',\n'))
var resourceGroupList = join(map(resourceGroupNames, g => '"${toLower(g)}"'), ', ')

var logItem = {
  version: 'KqlItem/1.0'
  size: 0
  timeContextFromParameter: 'TimeRange'
  queryType: 0
  resourceType: 'microsoft.operationalinsights/workspaces'
  crossComponentResources: [
    workspaceId
  ]
}
var graphItem = {
  version: 'KqlItem/1.0'
  size: 0
  queryType: 1
  resourceType: 'microsoft.resourcegraph/resources'
  crossComponentResources: [
    subscription().id
  ]
}
var usd = {
  formatter: 0
  numberFormat: {
    unit: 0
    options: {
      style: 'decimal'
      maximumFractionDigits: 4
    }
  }
}

var workbookContent = {
  version: 'Notebook/1.0'
  items: [
    {
      type: 1
      name: 'intro'
      content: {
        json: join([
          '# Cost of the agents per business unit (FR-20)'
          'Built from the input and output tokens and the model calls recorded on the launch span of the agent runner (`ama17.launch`). The business unit is one reconciliation run for A-01 and one registered proposal for A-02 to A-05.'
          '**Unit prices are assumptions.** Per 1 million tokens: ${join(map(modelPrices, p => '`${p.deployment}` input USD ${p.inputUsdPer1M}, output USD ${p.outputUsdPer1M}'), '; ')} (source of the defaults: Azure retail prices API https://prices.azure.com, South India, Data Zone Standard list price, retrieved 2026-11-07). The discount for cached input is not applied because the span has no count of it (upper-bound estimate). Costs are shown in USD only. To change the prices, edit `modelPrices` in `infra/main.bicep` and deploy again.'
        ], '\n\n')
      }
    }
    {
      type: 9
      name: 'parameters'
      content: {
        version: 'KqlParameterItem/1.0'
        parameters: [
          {
            id: 'b3f2a9c4-5d61-4e8a-9f1b-2c7d8e0a4b16'
            version: 'KqlParameterItem/1.0'
            name: 'TimeRange'
            label: 'Period'
            type: 4
            isRequired: true
            value: {
              durationMs: 604800000
            }
            typeSettings: {
              selectableValues: [
                { durationMs: 86400000 }
                { durationMs: 259200000 }
                { durationMs: 604800000 }
                { durationMs: 1209600000 }
                { durationMs: 2592000000 }
              ]
              allowCustom: true
            }
          }
        ]
        style: 'pills'
        queryType: 0
        resourceType: 'microsoft.operationalinsights/workspaces'
      }
    }
    {
      type: 3
      name: 'cost-by-agent'
      content: union(logItem, {
        title: 'Tokens, calls and cost per agent'
        query: '${costBase}\n${loadTextContent('../workbooks/agent-cost/cost-by-agent.kql')}'
        visualization: 'table'
        gridSettings: {
          formatters: [
            union(usd, { columnMatch: 'costUsd|usdPerUnit|usdPerRun|usdPerProposal' })
          ]
          labelSettings: [
            { columnId: 'agent', label: 'Agent' }
            { columnId: 'deployment', label: 'Model (deployment)' }
            { columnId: 'launches', label: 'Launches' }
            { columnId: 'runs', label: 'Runs' }
            { columnId: 'modelCalls', label: 'Model calls' }
            { columnId: 'inputTokens', label: 'Input tokens' }
            { columnId: 'outputTokens', label: 'Output tokens' }
            { columnId: 'tokensPerCall', label: 'Tokens per call' }
            { columnId: 'proposals', label: 'Proposals (registered)' }
            { columnId: 'costUsd', label: 'Cost (USD)' }
            { columnId: 'businessUnit', label: 'Business unit' }
            { columnId: 'units', label: 'Units' }
            { columnId: 'usdPerUnit', label: 'Per unit (USD)' }
            { columnId: 'usdPerRun', label: 'Per run (USD)' }
            { columnId: 'usdPerProposal', label: 'Per proposal (USD)' }
          ]
        }
      })
    }
    {
      type: 3
      name: 'cost-daily'
      content: union(logItem, {
        title: 'Cost per day and agent (USD)'
        query: '${costBase}\n${loadTextContent('../workbooks/agent-cost/cost-daily.kql')}'
        visualization: 'barchart'
      })
    }
    {
      type: 3
      name: 'cost-by-launch'
      content: union(logItem, {
        title: 'Cost per launch (launches with runs, newest 200)'
        query: '${costBase}\n${loadTextContent('../workbooks/agent-cost/cost-by-launch.kql')}'
        visualization: 'table'
        gridSettings: {
          formatters: [
            union(usd, { columnMatch: 'costUsd' })
          ]
        }
      })
    }
    {
      type: 1
      name: 'guide'
      content: {
        json: loadTextContent('../workbooks/agent-cost/guide.md')
      }
    }
    {
      type: 3
      name: 'security-summary'
      content: union(graphItem, {
        title: 'Defender for Cloud recommendations (count by resource group, state and severity)'
        query: replace(loadTextContent('../workbooks/agent-cost/security-summary.kql'), '{{RESOURCE_GROUPS}}', resourceGroupList)
        visualization: 'table'
      })
    }
    {
      type: 3
      name: 'security-recommendations'
      content: union(graphItem, {
        title: 'Unhealthy recommendations'
        query: replace(loadTextContent('../workbooks/agent-cost/security-recommendations.kql'), '{{RESOURCE_GROUPS}}', resourceGroupList)
        visualization: 'table'
        gridSettings: {
          formatters: [
            {
              columnMatch: 'portalLink'
              formatter: 7
              formatOptions: {
                linkTarget: 'Url'
                linkLabel: 'Open'
              }
            }
          ]
        }
      })
    }
  ]
  fallbackResourceIds: [
    workspaceId
  ]
  '$schema': 'https://github.com/Microsoft/Application-Insights-Workbooks/blob/master/schema/workbook.json'
}

resource workbook 'Microsoft.Insights/workbooks@2023-06-01' = {
  name: guid(resourceGroup().id, 'Microsoft.Insights/workbooks', displayName)
  location: location
  tags: tags
  kind: 'shared'
  properties: {
    displayName: displayName
    category: 'workbook'
    sourceId: workspaceId
    version: 'Notebook/1.0'
    serializedData: string(workbookContent)
  }
}

output id string = workbook.id
output name string = workbook.name
