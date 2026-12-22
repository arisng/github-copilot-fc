# Google Workspace CLI - Troubleshooting Guide

Six common failure modes diagnosed step by step, extracted from
[SKILL.md](../SKILL.md).

## Troubleshooting

### Issue 1: "API not enabled in Cloud Console"

**Error**: `403 Forbidden: The user has not granted the application the required scopes.`

**Solution**:

1. Go to Google Cloud Console: <https://console.cloud.google.com>
2. Enable the required APIs:
   - Gmail API
   - Google Drive API
   - Google Calendar API
   - Google Sheets API
   - Google Docs API
   - Google Chat API
   - Admin SDK
3. Re-authenticate with gws:

   ```powershell
   gws auth revoke
   gws auth setup
   ```

### Issue 2: "Permission denied" after authentication

**Error**: `403 Forbidden: Permission denied. User must have appropriate permissions in the Google Cloud project.`

**Solution**:

- OAuth scopes may be too restrictive. Check current scopes:

  ```powershell
  gws auth status
  ```

- Re-authenticate with broader scopes:

  ```powershell
  gws auth revoke
  gws auth setup --scopes "gmail.modify,drive.file,calendar.events,sheets,docs,chat,admin.directory.user"
  ```

- Contact workspace admin to grant API access at domain level

### Issue 3: "Rate limited" (429 Too Many Requests)

**Error**: `429 Too Many Requests: Quota exceeded for quota metric 'Gmail API Queries' and limit 'USER_100sec'.`

**Solution**:

- Reduce request rate:

  ```powershell
  # Add delay between batch operations
  gws gmail batch-modify --ids $ids --page-delay 1000 `
    --output json
  ```

- Reduce page size:

  ```powershell
  # Fetch smaller batches
  gws gmail search --query $query --limit 10 --page-limit 5 `
    --output json
  ```

- Wait and retry with exponential backoff:

  ```powershell
  $retryCount = 0
  while ($retryCount -lt 3) {
      try {
          $result = gws gmail search --query $query --output json
          break
      } catch {
          $retryCount++
          $waitTime = [Math]::Pow(2, $retryCount)
          Write-Host "Rate limited. Retrying in $waitTime seconds..."
          Start-Sleep -Seconds $waitTime
      }
  }
  ```

### Issue 4: "Token expired"

**Error**: `401 Unauthorized: OAuth token has expired.`

**Solution**:

- Refresh token automatically:

  ```powershell
  gws auth login --refresh
  ```

- Or re-authenticate completely:

  ```powershell
  gws auth revoke
  gws auth setup
  ```

### Issue 5: "File not found" in Drive operations

**Error**: `404 Not Found: File not found: invalid file ID.`

**Solution**:

- Verify file ID format (should be alphanumeric, ~30 characters):

  ```powershell
  # Get file ID from Drive UI or list:
  gws drive list --query "name='myfile.txt'" --output json
  ```

- Check if file is in trash:

  ```powershell
  gws drive list --query "name='myfile.txt' and trashed=true" --output json
  ```

- Share the file with your account (if owned by another user):

  ```powershell
  gws drive share --file-id $fileId --role reader --emails "your@example.com"
  ```

### Issue 6: "Network timeout" on large operations

**Error**: `408 Request Timeout: The request timed out.`

**Solution**:

- Increase timeout:

  ```powershell
  gws --timeout 120 sheets get --spreadsheet-id $id --range "Sheet1!A:Z" `
    --output json
  ```

- Use pagination for large datasets:

  ```powershell
  gws sheets get --spreadsheet-id $id --range "Sheet1!A1:D1000" `
    --paginate --page-size 500 `
    --output json
  ```

- Split operation into smaller chunks:

  ```powershell
  # Process 1000 rows at a time
  for ($i = 1; $i -le 100000; $i += 1000) {
      $end = $i + 1000
      gws sheets get --spreadsheet-id $id `
        --range "Sheet1!A$i:D$end" `
        --output json
  }
  ```
