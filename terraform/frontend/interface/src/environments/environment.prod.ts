export const environment = {
  production: true,
  stage: 'prod',
  build: '2.2.4',
  buildDateTime: '2026-12-11 13:05 EST',
  resource_urls: {
    portal: 'portal.sdc.dot.gov',
    portal_api: 'portal-api.sdc.dot.gov/v1',
    guacamole: 'guacamole.sdc.dot.gov',
    sftp: 'sftp.sdc.dot.gov',
    // Set from the MFA repo's enroll_api_url output once it is deployed to prod.
    mfa_enroll_api: '',
  },

  auth_config: {
    authority: 'https://cognito-idp.us-east-1.amazonaws.com/us-east-1_TgCjgpriJ',
    redirectUrl: window.location.origin + '/login/redirect',
    clientId: '51nhfldlrp6e62cdo360fh9o78',
    scope: 'email openid profile',
    responseType: 'code'
  },

  logout_url: 'https://auth.portal.sdc.dot.gov/logout?client_id=51nhfldlrp6e62cdo360fh9o78&logout_uri=' + window.location.origin + '/index.html'
};
