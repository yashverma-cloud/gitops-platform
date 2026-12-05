# gitops-platform

GitOps on a local kind cluster: Argo CD deploys one workload to dev and prod from Kustomize overlays, and Git is
the only way to change either. It is built in steps; the first step (cluster, Argo CD, app of apps, two
environments) arrives by pull request.
