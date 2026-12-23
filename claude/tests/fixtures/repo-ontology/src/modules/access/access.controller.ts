// Intent: capture bare and nested arguments without the enclosing call.
router.use(authenticateToken, requireRole('store_owner', 'admin'), noCacheHeaders);
router.get('/roles', requireRole(resolveRole('staff)')), listRoles);
