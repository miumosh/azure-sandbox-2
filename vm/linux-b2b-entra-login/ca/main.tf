locals {
  # 対象アプリ: Microsoft Azure Linux Virtual Machine Sign-In (Linux VM の Entra ログイン)
  # first-party アプリなので client_id を直書き
  linux_vm_sign_in_app_id = "ce6ff14a-7fdc-4685-bbe0-f6afdfcfa8e0"
}

resource "azuread_conditional_access_policy" "block_guest_linux_vm" {
  display_name = "TEST - Block B2B guests from Azure Linux VM Sign-In"
  state        = var.policy_state

  conditions {
    client_app_types = ["all"]

    applications {
      included_applications = [local.linux_vm_sign_in_app_id]
    }

    users {
      included_guests_or_external_users {
        guest_or_external_user_types = var.guest_or_external_user_types
        external_tenants {
          membership_kind = "all"
        }
      }
    }
  }

  grant_controls {
    operator          = "OR"
    built_in_controls = ["block"]
  }
}
