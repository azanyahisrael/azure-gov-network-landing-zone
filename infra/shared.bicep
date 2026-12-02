@export()
@description('Diagnostic setting body that sends every log category of a resource to the lab workspace.')
func allLogsTo(workspaceId string) object => {
  workspaceId: workspaceId
  logs: [
    { categoryGroup: 'allLogs', enabled: true }
  ]
}
