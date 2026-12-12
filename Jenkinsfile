// CI parity with .github/workflows/ci.yml, for teams that run Jenkins.
// Needs a Jenkins agent with python3 (with venv), git and Docker access.
// Run it once locally (README: "Run the Jenkinsfile locally") and screenshot the stage view.
//
// Deployment stays in GitHub Actions on purpose: GitHub's OIDC gives short-lived
// AWS credentials. Jenkins would need stored keys or an IAM role on its host.
pipeline {
  agent any

  options {
    timeout(time: 30, unit: 'MINUTES')
    disableConcurrentBuilds()
    buildDiscarder(logRotator(numToKeepStr: '20'))
  }

  environment {
    IMAGE             = "delivery-lab-api:jenkins-${env.BUILD_NUMBER}"
    HADOLINT_IMAGE    = 'hadolint/hadolint:v2.12.0'
    TERRAFORM_IMAGE   = 'hashicorp/terraform:1.10.5'
    KUBECONFORM_IMAGE = 'ghcr.io/yannh/kubeconform:v0.6.7'
    TRIVY_IMAGE       = 'aquasec/trivy:0.58.1'
  }

  stages {
    stage('Checkout') {
      steps {
        checkout scm
      }
    }

    stage('Lint & unit tests') {
      steps {
        sh '''
          python3 -m venv .venv
          . .venv/bin/activate
          pip install -q -r app/requirements-dev.txt
          ruff check app
          cd app && pytest -q --junitxml=../reports/junit.xml
        '''
      }
      post {
        always {
          junit allowEmptyResults: true, testResults: 'reports/junit.xml'
        }
      }
    }

    stage('Static checks') {
      parallel {
        stage('Dockerfile') {
          steps {
            sh 'docker run --rm -i "$HADOLINT_IMAGE" < app/Dockerfile'
          }
        }
        stage('Terraform') {
          steps {
            sh '''
              docker run --rm -v "$WORKSPACE/infra:/infra" -w /infra --entrypoint sh "$TERRAFORM_IMAGE" \
                -c "terraform fmt -check -diff -recursive && terraform init -backend=false -input=false && terraform validate"
            '''
          }
        }
        stage('Kubernetes manifests') {
          steps {
            sh '''
              docker run --rm -v "$WORKSPACE/k8s:/k8s:ro" "$KUBECONFORM_IMAGE" \
                -strict -summary -ignore-filename-pattern kustomization.yaml /k8s
            '''
          }
        }
      }
    }

    stage('Build image') {
      steps {
        sh 'docker build --build-arg APP_VERSION="$(git rev-parse --short HEAD)" -t "$IMAGE" app'
      }
    }

    stage('Scan image') {
      steps {
        sh '''
          docker run --rm -v /var/run/docker.sock:/var/run/docker.sock "$TRIVY_IMAGE" \
            image --exit-code 1 --severity CRITICAL --ignore-unfixed --no-progress "$IMAGE"
        '''
      }
    }

    stage('Container smoke test') {
      steps {
        // The check runs inside the container's own network namespace, so it works
        // whether Jenkins runs on the host or inside Docker (no port publishing needed).
        sh '''
          docker rm -f "lab-smoke-$BUILD_NUMBER" >/dev/null 2>&1 || true
          docker run -d --name "lab-smoke-$BUILD_NUMBER" "$IMAGE"
          docker exec -i "lab-smoke-$BUILD_NUMBER" python - < scripts/container_smoke.py
        '''
      }
    }
  }

  post {
    always {
      sh '''
        docker rm -f "lab-smoke-$BUILD_NUMBER" >/dev/null 2>&1 || true
        docker image rm -f "$IMAGE" >/dev/null 2>&1 || true
      '''
    }
  }
}
