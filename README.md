This PowerShell script connects to a network switch via HTTP and extracts VLAN configuration data (such as PVIDs and VLAN member/tag ports) from its Web UI response.

### 📝 Features

- Logs into a switch using stored credentials (via Windows Credential Manager).
- Downloads VLAN configuration from a specified path (default: `/VLAN_1Q_List_data.js`).
- Parses the JSON-like JavaScript response to extract:
  - Port count
  - PVID (Port VLAN ID) assignments per port (P1–P8)
  - VLAN membership and tagging information (member ports and tagged ports)
- Supports optional **bit-reversal** for port numbering (useful when the switch uses MSB=port1 instead of LSB=port1).
- Option to **save raw response** for debugging or troubleshooting.

### 🔧 Usage

```powershell
.\Fetch-Vlan-Config.ps1 -SwitchAddress "192.168.1.100" -Target "MySwitch" -TimeoutSec 10 -ReverseBits
```

#### Parameters

| Parameter | Description |
|--------|-------------|
| `-SwitchAddress` | IP address of the switch (required). |
| `-Target` | Name of the credential store entry (e.g., "MySwitch") – used to retrieve login credentials. (required). |
| `-DataPath` | Path to the VLAN data file on the switch (default: `/VLAN_1Q_List_data.js`). |
| `-TimeoutSec` | Timeout in seconds for HTTP operations (default: 10). |
| `-ReverseBits` | If set, reverses port numbering (MSB = port1). Default is LSB = port1. |
| `-SaveRaw` | Saves the raw JavaScript response to a file (default: `vlan_data.js`). |

> ✅ The script uses **PowerShell 5.1+** and requires the `CredentialManager` module.

---

### 🔐 Credential Handling

- The script retrieves credentials from **Windows Credential Manager** using the specified target name.
- If credentials are not found, it fails with an error.

> ⚠️ You must store the switch login credentials in Credential Manager before running this script.

**To store credentials:**
```powershell 
Import-Module CredentialManager
New-StoredCredential -Target 'MySwitch'  -UserName 'admin'  -Password 'YourAdminPasswordForZyxel' -Persist LocalMachine
```

---

### 🔐 Password Obfuscation

To prevent sensitive passwords from being exposed in logs or scripts:
- The script **encrypts** the password by shifting each character and wrapping it with random characters.
- This ensures that the actual password is never logged or passed in plain text.

> Example: `admin123` → transformed into a scrambled string of random chars and encoded values.

---

### 🌐 HTTP Communication

- Uses standard HTTP POST to log in and retrieve data.
- Sends a `token` cookie to validate the login session.
- On success, the script maintains a session to avoid re-authentication during data retrieval.

> ❌ If the login fails (e.g., invalid credentials or missing token), the script will fail with a clear error message.

---

### 📂 Output

The script outputs a **structured JSON** object containing:

```json
{
  "Switch": "192.168.1.100",
  "Ports": 8,
  "PVIDs": {
    "P1": 1,
    "P2": 1,
    ...
  },
  "VLANs": [
    {
      "Vlan": 1,
      "Ports": {
        "P1": "tag",
        "P2": "untag",
        "P3": "non-member"
      }
    },
    ...
  ]
}
```

This format is ideal for further processing (e.g., automation, IaC).

---

### 🛠️ Troubleshooting

| Issue | Solution |
|------|----------|
| `Module 'CredentialManager' is required` | Run: `Install-Module CredentialManager` |
| Login fails | Verify credentials and switch IP address. Ensure the path `/VLAN_1Q_List_data.js` is correct. |
| Missing `qvlans` in response | Path or login may be incorrect. Check switch documentation. |
| Raw output not saved | Ensure `-SaveRaw` is used. File is saved as `vlan_data.js`. |
| Port numbering is wrong | Use `-ReverseBits` if the switch uses MSB=port1. |

---

### 📚 Notes

- The script assumes the switch returns a response object with `qvlans`, `pvids`, and `port_nums` key-value pairs.
- All operations are performed over HTTP (no HTTPS support).
- This script is provided for internal network monitoring and configuration analysis only. It is not intended for production environments without thorough validation and risk assessment. The author assumes no responsibility for **data loss**, **system disruption**, or **unintended consequences** resulting from its use.

---

> 📝 *Author: petr.rasin@gmail.com*  
> 🔗 *GitHub / Repository: [link]*

---