terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    # Endpoint network access setting (SecuredByPerimeter, Disabled) missing from AzureRM.
    azapi = {
      source  = "azure/azapi"
      version = ">= 2.0.0, < 3.0.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.0.0, < 6.0.0"
    }
  }
}
