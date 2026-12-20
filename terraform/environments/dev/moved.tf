# -----------------------------------------------------------------------------
# moved blocks = refactoring without destroy/create.
#
# History: the data lake module was first instantiated as module "lake". It was
# renamed to module "data_lake". Without this block Terraform would plan to
# DESTROY every bucket under module.lake and CREATE new ones under
# module.data_lake. With it, Terraform rewrites the addresses in state.
#
# If module.lake does not exist in a state (e.g. a fresh environment), the
# block is a no-op. Keep moved blocks until every state that could contain the
# old address has been applied, then you may delete them.
# -----------------------------------------------------------------------------

moved {
  from = module.lake
  to   = module.data_lake
}
