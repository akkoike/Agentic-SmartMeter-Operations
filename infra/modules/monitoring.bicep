// Log Analytics workspace with a daily cap, and an optional workspace-based Application Insights.

@description('Region of the workspace.')
param location string

@description('Tags applied to every resource.')
param tags object

@description('Log Analytics workspace name.')
param workspaceName string

@description('Daily ingestion cap in GB (demo value).')
param dailyQuotaGb string

@description('Retention in days.')
param retentionInDays int = 30

@description('Application Insights name. Empty to skip.')
param appInsightsName string = ''

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: workspaceName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
    workspaceCapping: {
      dailyQuotaGb: json(dailyQuotaGb)
    }
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = if (!empty(appInsightsName)) {
  name: empty(appInsightsName) ? 'unused' : appInsightsName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
    SamplingPercentage: 100
    DisableLocalAuth: true
  }
}

// Application Insights creates the next two resources automatically without tags. They are declared here with the
// same names and settings so that they carry the required tags and can be recreated from IaC.
resource smartDetectionActionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = if (!empty(appInsightsName)) {
  name: 'Application Insights Smart Detection'
  location: 'Global'
  tags: tags
  properties: {
    groupShortName: 'SmartDetect'
    enabled: true
    armRoleReceivers: [
      {
        name: 'Monitoring Contributor'
        roleId: '749f88d5-cbae-40b8-bcfc-e573ddc772fa'
        useCommonAlertSchema: true
      }
      {
        name: 'Monitoring Reader'
        roleId: '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
        useCommonAlertSchema: true
      }
    ]
  }
}

resource failureAnomaliesRule 'Microsoft.AlertsManagement/smartDetectorAlertRules@2021-04-01' = if (!empty(appInsightsName)) {
  name: 'Failure Anomalies - ${appInsightsName}'
  location: 'global'
  tags: tags
  properties: {
    description: 'Failure Anomalies notifies you of an unusual rise in the rate of failed HTTP requests or dependency calls.'
    state: 'Enabled'
    severity: 'Sev3'
    frequency: 'PT1M'
    detector: {
      id: 'FailureAnomaliesDetector'
    }
    scope: [
      appInsights.id
    ]
    actionGroups: {
      groupIds: [
        smartDetectionActionGroup.id
      ]
    }
  }
}

output workspaceId string = workspace.id
output appInsightsId string = empty(appInsightsName) ? '' : appInsights!.id
output appInsightsConnectionString string = empty(appInsightsName) ? '' : appInsights!.properties.ConnectionString
