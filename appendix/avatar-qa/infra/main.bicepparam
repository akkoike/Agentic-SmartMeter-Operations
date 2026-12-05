using 'main.bicep'

param location = 'centralindia'
param embeddingLocation = 'southindia'
param env = 'dev'

// Comma-separated object IDs of the operators and users (az ad signed-in-user show --query id -o tsv).
param userObjectIds = filter(split(readEnvironmentVariable('AMA17_AVATAR_USERS', ''), ','), x => !empty(trim(x)))

// Comma-separated plain IPs (no /32) for the Voice Live endpoint. Empty: all networks, Entra ID only.
param allowedIps = filter(split(readEnvironmentVariable('AMA17_AVATAR_IPS', ''), ','), x => !empty(trim(x)))

// Set by 2-deploy.ps1 from .azure/state.json (3-build-image.ps1 and 4-easyauth-app.ps1). Empty skips the app.
param appImage = readEnvironmentVariable('AMA17_AVATAR_IMAGE', '')
param authClientId = readEnvironmentVariable('AMA17_AVATAR_AUTH_CLIENT_ID', '')

// Comma-separated CIDR ranges allowed to reach the app. Empty: all (sign-in is still required).
param appAllowedCidrs = filter(split(readEnvironmentVariable('AMA17_AVATAR_APP_CIDRS', ''), ','), x => !empty(trim(x)))
