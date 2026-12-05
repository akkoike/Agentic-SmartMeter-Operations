// Azure Monitor workbook: health of the demo environment (T-74, NFR-07, R-13). Where to look when something breaks, in
// order: the stages of the data path, Resource Health and Azure service health, errors, and the flow of proposals. The
// queries live in infra/workbooks/health/; tests/integration/monitoring/Invoke-HealthWorkbookQuery.ps1 runs the same text.
// This workbook only shows the state; it sends no notification.

@description('Region of the workbook.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Display name of the workbook (naming rule of design doc 2.1). The resource name is a GUID derived from it.')
param displayName string

@description('Log Analytics workspace of the receiving side (diagnostic logs, platform metrics and Application Insights).')
param workspaceId string

@description('Resource groups whose Resource Health and Fabric capacity are shown.')
param resourceGroupNames array

@description('Display names of the regions whose Azure service health events are shown (for example South India).')
param regionNames array

var resourceGroupList = join(map(resourceGroupNames, g => '"${toLower(g)}"'), ', ')
var regionList = join(map(regionNames, r => '"${r}"'), ', ')
var resourceHealthApiVersion = '2025-05-01'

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

// Icons for the state columns: the queries write OK, Check and No activity; Resource Health writes its own states.
var stateIcons = {
  formatter: 18
  formatOptions: {
    thresholdsOptions: 'icons'
    thresholdsGrid: [
      { operator: 'startsWith', thresholdValue: 'Check', representation: 'warning', text: '{0}{1}' }
      { operator: 'startsWith', thresholdValue: 'No activity', representation: 'unknown', text: '{0}{1}' }
      { operator: '==', thresholdValue: 'Unavailable', representation: 'failed', text: '{0}{1}' }
      { operator: '==', thresholdValue: 'Degraded', representation: 'warning', text: '{0}{1}' }
      { operator: '==', thresholdValue: 'Unknown', representation: 'unknown', text: '{0}{1}' }
      { operator: '==', thresholdValue: 'Paused', representation: 'warning', text: '{0}{1}' }
      { operator: '==', thresholdValue: 'Suspended', representation: 'warning', text: '{0}{1}' }
      { operator: 'Default', representation: 'success', text: '{0}{1}' }
    ]
  }
}

func section(name string, text string) object => {
  type: 1
  name: name
  content: {
    json: text
  }
}

// Resource Health through the Azure Resource Manager query type (Resource Graph holds no availability status for these
// resource types). $top=100 keeps every resource of a group on one page; the id is cut down to the resource type and name.
var resourceHealthItems = [for (g, i) in resourceGroupNames: {
  type: 3
  name: 'resource-health-${i}'
  content: {
    version: 'KqlItem/1.0'
    title: 'Resource health: ${g}'
    queryType: 12
    size: 0
    visualization: 'table'
    query: string({
      version: 'ARMEndpoint/1.0'
      data: null
      headers: []
      method: 'GET'
      path: '/subscriptions/${subscription().subscriptionId}/resourceGroups/${g}/providers/Microsoft.ResourceHealth/availabilityStatuses'
      urlParams: [
        { key: 'api-version', value: resourceHealthApiVersion }
        { key: '$top', value: '100' }
      ]
      batchDisabled: false
      transformers: [
        {
          type: 'jsonpath'
          settings: {
            tablePath: '$.value'
            columns: [
              { path: '$.properties.availabilityState', columnid: 'state' }
              { path: '$.id', columnid: 'resource', substringRegexMatch: '^.*?/providers/[^/]+/[^/]+/([^/]+)/providers/.*$', substringReplace: '$1' }
              { path: '$.id', columnid: 'type', substringRegexMatch: '^.*?/providers/([^/]+/[^/]+)/[^/]+/providers/.*$', substringReplace: '$1' }
              { path: '$.properties.summary', columnid: 'summary' }
              { path: '$.properties.reasonType', columnid: 'reason' }
              { path: '$.properties.occuredTime', columnid: 'since', columnType: 'datetime' }
            ]
          }
        }
      ]
    })
    gridSettings: {
      formatters: [
        union(stateIcons, { columnMatch: 'state' })
      ]
      sortBy: [
        { itemKey: 'state', sortOrder: 2 }
      ]
      labelSettings: [
        { columnId: 'state', label: 'State' }
        { columnId: 'resource', label: 'Resource' }
        { columnId: 'type', label: 'Type' }
        { columnId: 'summary', label: 'Summary' }
        { columnId: 'reason', label: 'Reason' }
        { columnId: 'since', label: 'In this state since' }
      ]
    }
  }
}]

var workbookContent = {
  version: 'Notebook/1.0'
  items: concat([
    section('intro', loadTextContent('../workbooks/health/guide.md'))
    {
      type: 9
      name: 'parameters'
      content: {
        version: 'KqlParameterItem/1.0'
        parameters: [
          {
            id: '6c0e7a52-3b9d-4f1e-8a26-74a17e5d0c01'
            version: 'KqlParameterItem/1.0'
            name: 'TimeRange'
            label: 'Period'
            type: 4
            isRequired: true
            value: {
              durationMs: 86400000
            }
            typeSettings: {
              selectableValues: [
                { durationMs: 3600000 }
                { durationMs: 14400000 }
                { durationMs: 43200000 }
                { durationMs: 86400000 }
                { durationMs: 259200000 }
                { durationMs: 604800000 }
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
    section('h-stages', '## 1. Stages of the data path\nThe last time each stage worked, from the field (mock side) to the operator\'s decision and the field\'s receipt. Stages 1 to 3 become "Check" after 30 minutes without activity, stage 4 after 25 hours. **The first stage that has stopped is where the failure is.** Stages 5 to 7 work only when something happens, so no activity is not necessarily a problem. In the chart, reads from Event Hubs may exceed writes (a reader re-reads after reconnecting); fewer reads than writes means Fabric is not reading.')
    {
      type: 3
      name: 'pipeline-stages'
      content: union(logItem, {
        query: loadTextContent('../workbooks/health/pipeline-stages.kql')
        visualization: 'table'
        gridSettings: {
          formatters: [
            union(stateIcons, { columnMatch: 'state' })
          ]
          labelSettings: [
            { columnId: 'stage', label: 'Stage' }
            { columnId: 'state', label: 'State' }
            { columnId: 'lastSeen', label: 'Last activity' }
            { columnId: 'minutesAgo', label: 'Minutes ago' }
            { columnId: 'events', label: 'Count in period' }
            { columnId: 'items', label: 'Breakdown' }
            { columnId: 'guide', label: 'Expected' }
          ]
        }
      })
    }
    {
      type: 3
      name: 'ingest-timeline'
      content: union(logItem, {
        title: 'Messages per 15 minutes (received → written to Event Hubs → read by Fabric)'
        query: loadTextContent('../workbooks/health/ingest-timeline.kql')
        visualization: 'timechart'
      })
    }
    section('h-platform', '## 2. Resource health and Azure service health\nThe state that Azure reports for each resource (Resource Health). "Unknown" means that this type of resource does not report a state or has not reported recently; it is not necessarily a problem. Azure incidents and planned maintenance appear in the table below.')
  ], resourceHealthItems, [
    {
      type: 3
      name: 'service-health'
      content: union(graphItem, {
        title: 'Azure incidents, planned maintenance and advisories (${join(regionNames, ', ')}, last 14 days)'
        query: replace(loadTextContent('../workbooks/health/service-health.kql'), '{{REGIONS}}', regionList)
        visualization: 'table'
        noDataMessage: 'No incident, maintenance or advisory for these regions in the last 14 days.'
        gridSettings: {
          labelSettings: [
            { columnId: 'trackingId', label: 'Tracking ID' }
            { columnId: 'eventKind', label: 'Type' }
            { columnId: 'eventStatus', label: 'State' }
            { columnId: 'eventTitle', label: 'Title' }
            { columnId: 'updated', label: 'Last update' }
            { columnId: 'regions', label: 'Region' }
            { columnId: 'services', label: 'Services' }
          ]
        }
      })
    }
    {
      type: 3
      name: 'fabric-capacity'
      content: union(graphItem, {
        title: 'Fabric capacity (when paused, everything inside Fabric stops)'
        query: replace(loadTextContent('../workbooks/health/fabric-capacity.kql'), '{{RESOURCE_GROUPS}}', resourceGroupList)
        visualization: 'table'
        gridSettings: {
          formatters: [
            union(stateIcons, { columnMatch: 'state' })
          ]
          labelSettings: [
            { columnId: 'name', label: 'Capacity' }
            { columnId: 'state', label: 'State' }
            { columnId: 'sku', label: 'SKU' }
            { columnId: 'location', label: 'Region' }
            { columnId: 'resourceGroup', label: 'Resource group' }
          ]
        }
      })
    }
    section('h-errors', '## 3. Errors\nWhat is failing. On the inbound API, suspect the client certificate (expired or not trusted) for 403, an XML schema violation for 400, and a backend problem for 5xx. A 404 without an API is an unrelated request that reached the public entry point (for example a scanner).')
    {
      type: 3
      name: 'errors-apim'
      content: union(logItem, {
        title: 'Requests that API Management answered with an error'
        query: loadTextContent('../workbooks/health/errors-apim.kql')
        visualization: 'table'
        noDataMessage: 'No error responses in the period.'
        gridSettings: {
          labelSettings: [
            { columnId: 'api', label: 'API' }
            { columnId: 'operation', label: 'Operation' }
            { columnId: 'responseCode', label: 'Response code' }
            { columnId: 'requests', label: 'Count' }
            { columnId: 'lastSeen', label: 'Last seen' }
            { columnId: 'reason', label: 'Reason' }
          ]
        }
      })
    }
    {
      type: 3
      name: 'errors-app'
      content: union(logItem, {
        title: 'Failures and exceptions of the apps (agent runner, proposal API, review screen)'
        query: loadTextContent('../workbooks/health/errors-app.kql')
        visualization: 'table'
        noDataMessage: 'No failures or exceptions in the period.'
        gridSettings: {
          labelSettings: [
            { columnId: 'failure', label: 'Type' }
            { columnId: 'app', label: 'App' }
            { columnId: 'name', label: 'Operation or target' }
            { columnId: 'detail', label: 'Detail' }
            { columnId: 'occurrences', label: 'Count' }
            { columnId: 'lastSeen', label: 'Last seen' }
          ]
        }
      })
    }
    {
      type: 3
      name: 'errors-azure'
      content: union(logItem, {
        title: 'Errors and availability reported by Azure services (Foundry: calls refused by a rate or quota limit, including the project API)'
        query: loadTextContent('../workbooks/health/errors-azure.kql')
        visualization: 'table'
        gridSettings: {
          formatters: [
            union(stateIcons, { columnMatch: 'state' })
          ]
          labelSettings: [
            { columnId: 'state', label: 'State' }
            { columnId: 'resource', label: 'Resource' }
            { columnId: 'metric', label: 'Metric' }
            { columnId: 'value', label: 'Value' }
            { columnId: 'unit', label: 'Unit' }
            { columnId: 'lastSeen', label: 'Last record' }
          ]
        }
      })
    }
    section('h-proposals', '## 4. Flow of proposals\nProposals per day: registered, approved, rejected, received by the field, and expired. Many expired proposals mean decisions are not keeping up (nothing that affects a customer is executed without a decision).')
    {
      type: 3
      name: 'proposals-flow'
      content: union(logItem, {
        query: loadTextContent('../workbooks/health/proposals-flow.kql')
        visualization: 'table'
        noDataMessage: 'No proposal activity in the period.'
        gridSettings: {
          labelSettings: [
            { columnId: 'day', label: 'Day (UTC)' }
            { columnId: 'registered', label: 'Registered' }
            { columnId: 'approved', label: 'Approved' }
            { columnId: 'rejected', label: 'Rejected' }
            { columnId: 'received', label: 'Received by the field' }
            { columnId: 'expired', label: 'Expired' }
          ]
        }
      })
    }
  ])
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
