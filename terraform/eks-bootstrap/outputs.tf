output "argocd_admin_password_command" {
  value = "kubectl --context eks-lab -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo"
}

output "argocd_portforward_command" {
  value = "kubectl --context eks-lab port-forward svc/argocd-server -n argocd 8080:443"
}
